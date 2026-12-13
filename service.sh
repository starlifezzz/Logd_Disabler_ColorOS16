#!/system/bin/sh
# ================================================================
# ColorOS 优化模块 - service.sh (late_start service)
# 执行时机：系统服务启动后
# 配置来源：/data/adb/coloros_optimize/config.json
#           （由 WebUI 写入，service.sh 只读执行）
# 支持双向操作：开启时优化，关闭时恢复原状
# v2.0 架构：30 个手写 if 块重构为"数据表 + 通用循环"，
#           新增禁用项只需在 PKG_TABLE 加一行，无需新增逻辑块
# ================================================================

PROP_PREFIX="persist.sys.coloros16_optimize_gui."   # 仅用于旧属性迁移（v1.x 兼容）
CONFIG="/data/adb/coloros_optimize/config.json"
WORK_DIR="/data/adb/logd_disabler"
LOG_FILE="$WORK_DIR/service.log"

mkdir -p "$WORK_DIR"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "$LOG_FILE"
}

# 【C 改造】日志轮转：超过 2000 行只保留最近 500 行。
#   原 log() 只有 >>，实测已累积到 1.3MB / 159 次开机（≈8.2KB/次），无界增长。
#   本脚本时钟在 late_start 已同步，date 时间可信，保留跨开机历史。
#   （post-fs-data.log 另用 uptime 时间戳 + 每次开机清空，见 post-fs-data.sh）
if [ -f "$LOG_FILE" ]; then
    _lines=$(wc -l < "$LOG_FILE" 2>/dev/null | tr -d ' ')
    if [ "${_lines:-0}" -gt 2000 ] 2>/dev/null; then
        tail -500 "$LOG_FILE" > "$LOG_FILE.tmp" 2>/dev/null \
            && mv "$LOG_FILE.tmp" "$LOG_FILE"
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [日志] 已轮转：$_lines 行 → 保留 500 行" >> "$LOG_FILE"
    fi
fi

log "========== service.sh 开始执行 =========="
# 【v2.1.2】开始即写入"运行中"标记（status=running），结束后覆写为 status=ok。
# WebUI 检测逻辑：读到 running/无文件 → 判定为开机优化未完成，跳过 Warn，
# 避免时序竞态误报（WebUI 早于 service.sh 完成 verifyCmd）。
echo "last_run=$(date '+%Y-%m-%d %H:%M:%S')" > "$WORK_DIR/service_status.log"
echo "status=running" >> "$WORK_DIR/service_status.log"

# ===================== 配置读取 =====================
# 【v2.0】所有开关状态统一从 config.json 读取（WebUI 唯一写入者）
is_on() {
    # 匹配形如 "  "key": true," 或 "  "key": true } 的行
    grep -qE "[\"']${1}[\"'][[:space:]]*:[[:space:]]*true" "$CONFIG" 2>/dev/null
}

# 判断开关是否被【显式关闭】（键不存在 = 默认开）
# 仅用于「默认启用」的项（当前只有 bootfix_masterkey）。
# 为什么不能直接用 is_on：升级用户的 config.json 里根本没有这个键，
# 若按 is_on 判会得到"关" → 装了万能钥匙的机器升级后重新卡开机。
is_off() {
    grep -qE "[\"']${1}[\"'][[:space:]]*:[[:space:]]*false" "$CONFIG" 2>/dev/null
}

# 默认启用（=true）的开关键。config 生成时对这些键兜底写 true；
# 不在 ALL_KEYS 里当普通 false 处理。必须与 WebUI FEATURES 的 defaultOn:true 一一对应。
DEFAULT_ON_KEYS="bootfix_masterkey"

# 读取 keep 白名单（逗号分隔字符串），无则返回空
get_keep() {
    grep -E "[\"']${1}_keep[\"'][[:space:]]*:[[:space:]]*" "$CONFIG" 2>/dev/null \
        | sed -E 's/.*: *"([^"]*)".*/\1/' | head -1
}

# ===================== 安装期备份恢复（2026-12-11） =====================
# 背景：v2.3.32 的卸载脚本会 rm -rf /data/adb/coloros_optimize（本版共用的配置目录）
#   并删除包归属基线。customize.sh 检测到该旧模块时，会把配置备份到
#   /data/adb/logd_disabler/.shared_state_backup/（该目录旧卸载脚本不会删除）。
# 这里做一次性恢复：仅当 config.json 缺失且备份存在时使用，恢复后删备份，
#   避免影响"手动删除 config.json 即重置"的既有用法。
STATE_BACKUP_DIR="$WORK_DIR/.shared_state_backup"
if [ ! -f "$CONFIG" ] && [ -f "$STATE_BACKUP_DIR/config.json" ]; then
    mkdir -p "$(dirname "$CONFIG")"
    if cp -f "$STATE_BACKUP_DIR/config.json" "$CONFIG" 2>/dev/null; then
        log "[迁移] config.json 丢失 → 已从安装期备份恢复（$STATE_BACKUP_DIR）"
        rm -rf "$STATE_BACKUP_DIR" 2>/dev/null
    fi
elif [ -f "$CONFIG" ] && [ -d "$STATE_BACKUP_DIR" ]; then
    # 配置完好 → 备份只在"安装后首次开机"窗口有用，用完即删，避免陈旧副本堆积
    rm -rf "$STATE_BACKUP_DIR" 2>/dev/null
fi

# ===================== 旧属性迁移（v1.x → v2.0） =====================
# 首次运行：若 config.json 不存在，则从旧 persist.sys.coloros16_optimize_gui.*
# 属性一次性迁移生成，保证升级不丢用户配置。
if [ ! -f "$CONFIG" ]; then
    log "[迁移] 未找到 config.json，尝试从旧 persist 属性迁移..."
    CONFIG_DIR="$(dirname "$CONFIG")"
    mkdir -p "$CONFIG_DIR"
    # 全部 38 个开关 key（含 2 个总开关），与 WebUI FEATURES 一一对应
    # 历史：v2.3.8 新增数据回传/遥测等 3 项（32 → 35）；v2.3.9 移除 MGLRU（35 → 34，注释未随实际计数更新）
    #       v2.3.23 新增第三方 SDK 遥测拦截 1 项（block_sdk_telemetry）
    #       v2.3.29 新增开机崩溃修复 1 项（bootfix_masterkey，默认 true，见 DEFAULT_ON_KEYS）
    ALL_KEYS="disable_logd block_ota lock_developer_options block_ads_and_tracking kill_redundant_processes system_prop_toggles memory_io_optimization disable_health_services disable_network_monitoring disable_gamespace disable_wallet_services disable_backup_services disable_ai_assistants disable_voice_assistants disable_theme_services disable_network_optimization disable_security_services disable_media_services disable_system_tools disable_speedview disable_quick_search disable_app_recover disable_notification_mgr disable_device_link disable_device_connect disable_remote_control disable_travel_engine disable_settings_related disable_screen_services disable_wifi_log disable_bluetooth_log disable_data_collection disable_telemetry_cloud disable_thermal_control block_cloud_hosts block_scene_hosts block_sdk_telemetry bootfix_masterkey"
    # keep 白名单 key（有子包的功能）
    KEEP_KEYS="block_ota_keep block_ads_and_tracking_keep disable_health_services_keep disable_network_monitoring_keep disable_gamespace_keep disable_wallet_services_keep disable_backup_services_keep disable_ai_assistants_keep disable_voice_assistants_keep disable_theme_services_keep disable_network_optimization_keep disable_security_services_keep disable_media_services_keep disable_system_tools_keep disable_speedview_keep disable_quick_search_keep disable_app_recover_keep disable_notification_mgr_keep disable_device_link_keep disable_device_connect_keep disable_remote_control_keep disable_travel_engine_keep disable_telemetry_cloud_keep"
    {
        echo "{"
        echo "  \"version\": 2,"
        first=1
        for key in $ALL_KEYS; do
            val=$(getprop "${PROP_PREFIX}${key}" 2>/dev/null)
            [ "$val" = "true" ] && v=true || v=false
            # 默认启用的项：旧 persist 属性里不可能有值，必须兜底为 true
            case " $DEFAULT_ON_KEYS " in *" $key "*) v=true ;; esac
            [ $first -eq 0 ] && echo ","
            printf '  "%s": %s' "$key" "$v"
            first=0
        done
        for kkey in $KEEP_KEYS; do
            kval=$(getprop "${PROP_PREFIX}${kkey}" 2>/dev/null)
            echo ","
            printf '  "%s": "%s"' "$kkey" "$kval"
        done
        echo ""
        echo "}"
    } > "$CONFIG.tmp" && mv "$CONFIG.tmp" "$CONFIG"
    log "[迁移] 完成：已生成 config.json"
fi

# 配置缺失或损坏时兜底：生成全 false 默认配置
# 【v2.3.19 修复·2026-10-03】文件存在但仅缺 version 键 → 原地注入修复（保留全部开关），
# 不再整体清空。实测 13:10:00 / 22:11:30 两次因丢 version 触发本兜底，
# 把用户配置清成全 false 并导致下一次 service 运行全量恢复（误 enable 所有包）。
if ! grep -q '"version"' "$CONFIG" 2>/dev/null; then
    CONFIG_DIR="$(dirname "$CONFIG")"
    mkdir -p "$CONFIG_DIR"
    if [ -f "$CONFIG" ] && [ "$(head -n1 "$CONFIG" 2>/dev/null)" = "{" ] \
        && sed -n '2p' "$CONFIG" 2>/dev/null | grep -q '":'; then
        # 美观 JSON（首行单独 {、第二行即首个键）→ 在 { 后插入 version 行，其余原样保留
        log "[迁移] config.json 缺 version 键 → 原地注入修复（保留全部开关，不清空）"
        {
            echo "{"
            echo "  \"version\": 2,"
            tail -n +2 "$CONFIG"
        } > "$CONFIG.tmp" && mv "$CONFIG.tmp" "$CONFIG"
    else
        log "[迁移] config.json 无效，生成默认配置（全部关闭）..."
        {
            echo "{"
            echo "  \"version\": 2,"
            ALL_KEYS="disable_logd block_ota lock_developer_options block_ads_and_tracking kill_redundant_processes system_prop_toggles memory_io_optimization disable_health_services disable_network_monitoring disable_gamespace disable_wallet_services disable_backup_services disable_ai_assistants disable_voice_assistants disable_theme_services disable_network_optimization disable_security_services disable_media_services disable_system_tools disable_speedview disable_quick_search disable_app_recover disable_notification_mgr disable_device_link disable_device_connect disable_remote_control disable_travel_engine disable_settings_related disable_screen_services disable_wifi_log disable_bluetooth_log disable_data_collection disable_telemetry_cloud disable_thermal_control block_cloud_hosts block_scene_hosts block_sdk_telemetry bootfix_masterkey"
            first=1
            for key in $ALL_KEYS; do
                # 默认启用的项兜底 true（与上面迁移分支一致）
                v=false
                case " $DEFAULT_ON_KEYS " in *" $key "*) v=true ;; esac
                [ $first -eq 0 ] && echo ","
                printf '  "%s": %s' "$key" "$v"
                first=0
            done
            echo ""
            echo "}"
        } > "$CONFIG.tmp" && mv "$CONFIG.tmp" "$CONFIG"
    fi
fi

# ===================== 云控域名阻断（hosts 合并覆盖） =====================
# 【为什么在模块内做】社区用户多数没装 bindhosts，域名拦截不能依赖外部模块。
# 【时序】post-fs-data 已挂过一次；这里延后 8 秒再合并一次，是为了排在
#   bindhosts 等 hosts 模块的 service.sh 挂载【之后】——否则本模块的域名段
#   会被对方的挂载层盖住（实测 bindhosts v2.1.5 在 service.sh 里做 bind）。
# 【警告】被拦域名解析到 0.0.0.0：场景卡片（出行/快递/日程）与短信推广可能不再刷新；
#   不影响通话/短信/网络/账号等核心功能。
# 【回滚】WebUI 关闭对应开关后重启，或卸载模块（uninstall.sh 会卸载挂载层）。
MODDIR=${0%/*}
if [ -f "$MODDIR/cloud_hosts.sh" ]; then
    . "$MODDIR/cloud_hosts.sh"
    ( sleep 8; cloud_hosts_apply ) &
else
    log "[CloudHosts] ⚠️ 未找到 cloud_hosts.sh，跳过域名阻断"
fi

# ===================== 包归属基线（v2.3.19-fix 2026-10-12） =====================
# 【社区反馈事故】装模块后，用户自己用爱玩机卸载/禁用的 App 被"恢复"回来了。
# 根因：旧版恢复路径只认 config 开关，无法区分
#   "本模块禁用的包" vs "用户自己禁用/卸载的包"：
#     - 可见但被禁用 → 无条件 pm enable（覆盖用户自己的禁用）
#     - 对 user0 不可见 → cmd package install-existing（把用户卸载的包复活）
# 方案：首次触碰任何包【之前】，把它的真实状态登记为"基线"（只记一次，永不覆盖）：
#   enabled / disabled / missing
#   - 禁用：基线非 enabled（= 用户既存状态）→ 本模块不接管、不 disable
#   - 恢复：仅 基线=enabled 且当前被禁用 的包才 pm enable（= 本模块禁的）
#           基线=disabled/missing 一律不动，绝不 install-existing
#   - 模块从不执行卸载（P0 铁律），故"对 user0 不可见"只可能是用户自己卸的
# 表位置：/data/adb/logd_disabler/pkg_orig_state.txt（每行 pkg|state）
ORIG_STATE_FILE="$WORK_DIR/pkg_orig_state.txt"

# 查询包当前真实状态：enabled / disabled / missing
pkg_live_state() {
    # -x 整行精确匹配：包名前缀撞车（如 com.oplus.ovoicemanager vs .wakeup）会误判存在
    if pmx pm list packages --user 0 2>/dev/null | grep -qxF "package:$1"; then
        if pmx pm list packages -d --user 0 2>/dev/null | grep -qxF "package:$1"; then
            echo "disabled"
        else
            echo "enabled"
        fi
    else
        echo "missing"
    fi
}

# 读基线（无记录返回空）
orig_state_of() {
    [ -f "$ORIG_STATE_FILE" ] || return 0
    grep -m1 "^$1|" "$ORIG_STATE_FILE" 2>/dev/null | cut -d'|' -f2
}

# 登记基线（只记一次，绝不覆盖）
record_orig() {
    [ -f "$ORIG_STATE_FILE" ] || : > "$ORIG_STATE_FILE" 2>/dev/null
    grep -q "^$1|" "$ORIG_STATE_FILE" 2>/dev/null && return 0
    echo "$1|$2" >> "$ORIG_STATE_FILE" 2>/dev/null
    return 0
}

# 首次运行自举（迁移保护）：幂等合并 —— 只补【尚无记录】的包，绝不改动已有基线。
#   - 旧版用户升级：config 为开 且 当前已被禁用 → 认领为 enabled（那是旧版模块禁的，
#     后续关开关必须能还原）；其余一律按当前真实状态登记（不认领用户既存状态）。
#   - 全新安装：config 全 false → 全部按当前真实状态登记 = 用户基线，天然安全。
#   - 多跑无害：已有记录的包直接跳过（避免把后来的用户操作误认成基线）。
# 【必须在任何 disable_pkg/enable_pkg 之前调用】
bootstrap_orig_states() {
    log "[Orig] 建立/合并包归属基线（只补无记录的包）"
    _EXTRA_TABLE='
block_ota|com.oplus.ota,com.oplus.sau,com.oplus.cota,com.oplus.romupdate,com.oplus.upgradeguide
block_ads_and_tracking|com.oplus.statistics.rom,com.oplus.onetrace,com.oplus.midas,com.oplus.qualityprotect
_bootfix|com.wifi.masterkey.lite'
    echo "$PKG_TABLE$_EXTRA_TABLE" | while IFS='|' read -r _k _p; do
        [ -z "$_k" ] && continue
        _on=0
        if is_on "$_k"; then _on=1; fi
        # _bootfix（masterkey）：默认由模块禁用 → 按"模块负责"认领
        # （否则升级用户会被记成 disabled → 卸载不还原 masterkey，破坏可逆性）
        # 但用户在 WebUI 显式关掉 bootfix_masterkey 后模块不再动它 → 也不认领（保持用户原状）
        if [ "$_k" = "_bootfix" ] && ! is_off "bootfix_masterkey"; then _on=1; fi
        for _pkg in $(echo "$_p" | tr ',' ' '); do
            [ -n "$(orig_state_of "$_pkg")" ] && continue
            _s=$(pkg_live_state "$_pkg")
            if [ "$_on" = "1" ] && [ "$_s" = "disabled" ]; then
                echo "$_pkg|enabled" >> "$ORIG_STATE_FILE"
            else
                echo "$_pkg|$_s" >> "$ORIG_STATE_FILE"
            fi
        done
    done
    log "[Orig] 基线合并完成：$(wc -l < "$ORIG_STATE_FILE" 2>/dev/null | tr -d ' ') 条"
    return 0
}

# ===================== 辅助函数 =====================

# ============================================================
# 【关键修复 2】pm 命令的访问路径
# 现象：service.sh 由 ksud 以 ksu 域执行，直接调用 pm 时
#       servicemanager 拒绝 ksu 域 find package 服务，导致
#       "cmd: Can't find service: package" 或 pm 输出为空
#       （被误判为"包不存在"）。
# 验证：WebUI 通过 ksu 的 root shell 执行 pm 是成功的
#       （系统完全启动后 PMS 就绪）。
# 方案：本模块内所有 pm/cmd 调用统一走 pmx()，优先用 su 提升，
#       无法提升时回退为直接调用（此时 sepolicy.rule 若已生效
#       也能工作）。
# ============================================================

# 一次性探测：su 是否可用（root 直连 ksud）
# 只要 su 能执行且输出包含 root uid 信息即认为可用。
PMX_USE_SU=0
if command -v su >/dev/null 2>&1; then
    SU_TEST=$(su -c "id" 2>&1)
    if echo "$SU_TEST" | grep -qE "uid=0|root"; then
        PMX_USE_SU=1
        log "[pmx] su 提升可用，pm 命令将通过 su 执行"
    else
        log "[pmx] ⚠️ su 存在但提升失败($SU_TEST)，将直接调用 pm"
    fi
else
    log "[pmx] ⚠️ 未找到 su 命令，将直接调用 pm"
fi

# 静默执行（丢弃 stderr，用于状态检查）
# 【修复 v2.0.1】函数内强制 IFS 为默认值再拼接 "$*"：
# 防止调用方残留的 IFS（如通用循环曾用 IFS=','）导致
# su -c 收到 "cmd,package,..." 形式的损坏命令。
pmx() {
    local OLDIFS=$IFS
    IFS=$(printf ' \t\n')
    if [ "$PMX_USE_SU" = "1" ]; then
        su -c "$*" 2>/dev/null
    else
        "$@" 2>/dev/null
    fi
    IFS=$OLDIFS
}

# 详细执行（保留 stderr，用于采集 result 排错）
pmx_verbose() {
    local OLDIFS=$IFS
    IFS=$(printf ' \t\n')
    if [ "$PMX_USE_SU" = "1" ]; then
        su -c "$*" 2>&1
    else
        "$@" 2>&1
    fi
    IFS=$OLDIFS
}

# ===================== 等待 PackageManager 真正就绪 =====================
# 【关键修复 3】service.sh 在 late_start 阶段执行时，PackageManagerService
# 可能尚未注册完成，此时 pm 命令会报 "cmd: Can't find service: package"
# 并导致 disable_pkg 误判"包不存在"（pm list 输出为空）。
# 之前用 service check 只验证 binder 服务注册，不代表 PMS 内部已就绪
# （systemReady 前 pm list packages 仍返回空）。
# 现在改为：轮询 pm list packages --user 0 直到真正能列出包，最多 120 秒。
log "[PMS] 等待 PackageManager 内部就绪（pm 可列出包）..."
PMS_READY=0
for i in $(seq 1 120); do
    if pmx pm list packages --user 0 2>/dev/null | grep -q "package:"; then
        PMS_READY=1
        log "[PMS] PackageManager 就绪（等待 ${i}s，pm 可列出包）"
        break
    fi
    # 每 15 秒记录一次诊断信息
    if [ $((i % 15)) -eq 0 ]; then
        SVCCK=$(service check package 2>/dev/null | grep -oE "found|running|not found" | head -1)
        log "[PMS] 仍在等待... (${i}s, service check: ${SVCCK:-unknown})"
    fi
    sleep 1
done
if [ "$PMS_READY" != "1" ]; then
    log "[PMS] ⚠️ 120 秒内 pm 仍无法列出包，pm 操作可能失败"
fi

# ===================== 0. 开机崩溃根因修复（2026-10-02） =====================
# 【根因·dropbox 实证】system_server 在 SyncManager.sendOnUnsyncableAccount()
#   向 com.wifi.masterkey.lite 的 AccountSyncV5Service 发起 bindService 时抛
#   java.lang.SecurityException: Not allowed to bind to service →
#   system_server 崩溃循环（单次开机内 69s/87s/104s 连崩 3 次）→ 卡开机。
#   2026-10-02 全部 9 条 system_server_crash 均为该同一堆栈。
# 【方案】PMS 就绪后立即 pm disable-user 该包（本脚本实测在崩溃前完成：
#   04:42:33 开始 → 04:42:44 完成，首崩 04:43:31）。禁用后其 SyncAdapter
#   不再进入 SyncManager 枚举 → 不再 bind → 不再崩。
#   pm disable-user 状态持久写入 package-restrictions.xml，一次成功永久生效。
# 【性质】v2.3.29 起挂开源开关 bootfix_masterkey（默认 true）。可在 WebUI 关闭；
#   关闭后本段完全不碰该包（既不禁用也不还原），归属基线也不认领它。
#   默认开是因为它防的是"进不去系统"，而没装该 App 的设备上本段是空操作。
# 【警告】警告：pm disable 会禁用整个应用（WiFi万能钥匙极速版），其功能不可用。
# 【回滚】WebUI 关闭本项后重启，或 pm enable com.wifi.masterkey.lite，或卸载本模块。
if [ "$PMS_READY" = "1" ]; then
    BOOTFIX_PKG="com.wifi.masterkey.lite"
    if is_off "bootfix_masterkey"; then
        # 键缺失 = 默认开；只有用户显式写成 false 才走到这里
        log "[BootFix] 开关 bootfix_masterkey=false（用户已在 WebUI 关闭）→ 不碰 $BOOTFIX_PKG"
    elif pmx pm list packages --user 0 | grep -qxF "$BOOTFIX_PKG"; then
        # 基线由 bootstrap_orig_states 的 _bootfix 条目认领为 enabled
        # （模块禁的一定要在卸载时还原）→ 此处不做归属判定，直接禁用。
        result=$(pmx_verbose pm disable-user --user 0 "$BOOTFIX_PKG")
        if echo "$result" | grep -qiE "new state: disabled|Success"; then
            log "[BootFix] ✅ 已禁用 $BOOTFIX_PKG（防 SyncManager bind 崩溃）: $result"
            am force-stop "$BOOTFIX_PKG" 2>/dev/null
        else
            log "[BootFix] ❌ 禁用失败 $BOOTFIX_PKG: $result"
        fi
    else
        log "[BootFix] $BOOTFIX_PKG 不在包列表（已禁用/卸载或不存在），无需处理"
    fi
else
    log "[BootFix] ⚠️ PMS 未就绪，跳过 $BOOTFIX_PKG 禁用"
fi

# 【v2.0.2】杀进程：禁用成功后立即清理该包残留进程
# 原因：pm disable-user 只阻止包再次启动，不会杀掉已运行进程
# （实测 exsystemservice/subsys 禁用后进程仍存活，直到重启）。
# 此处补一刀 pkill，让禁用立即生效、立刻释放内存。
# 【回滚 v2.3.1】恢复 pkill -f 方案（pgrep -U 在 Android 上不安全，
# 可能返回所有 PID 导致 kill -9 误杀 system_server 等关键进程 → 黑屏）
# 循环 2 次（间隔 2 秒）：部分常驻系统组件被杀后可能被系统短暂拉起。
kill_pkg_procs() {
    local pkg="$1"
    local i
    # 【v2.0.3】先 am force-stop（对 persistent 进程有效，会连同其所有服务/广播一起终止）
    am force-stop "$pkg" 2>/dev/null
    for i in 1 2; do
        if pkill -f "$pkg" 2>/dev/null; then
            log "  🔪 已终止残留进程: $pkg (第${i}次)"
            sleep 2
        else
            [ "$i" = "1" ] && log "  📭 无残留进程: $pkg"
            return 0
        fi
    done
    log "  ⚠️ $pkg 持续存活（persistent），已尝试多轮强杀"
}

# 禁用包：方法1 pm disable-user → 方法2 pm disable（全局兜底）；绝不 uninstall
# 【2026-10-02 事故】原"方法2=pm uninstall -k"已移除：与手动卸载 thirdkit
# 致不开机的命令同族（见 coloros.md P0 铁律），模块永不执行卸载。
# 第二个参数为可选 keep 键名（如 disable_ai_assistants），
# 若该包在 config.json 的 <key>_keep（逗号分隔）中则跳过禁用——
# 用于支持 WebUI 单独启用子包。
# 【v2.0.2】成功后自动调用 kill_pkg_procs 清理残留进程。
disable_pkg() {
    local pkg="$1"
    local keep_key="$2"
    # 【v2.3.19-fix】归属判定：首次触碰先登记基线（模块安装前的真实状态）。
    # 基线非 enabled（用户自己已禁用 / 已卸载 / 本机无此包）→ 本模块不接管，
    # 既不 disable 也不在将来"恢复"它 —— 用户既存状态必须原样保留。
    local _live _orig
    _live=$(pkg_live_state "$pkg")
    record_orig "$pkg" "$_live"
    _orig=$(orig_state_of "$pkg")
    if [ "$_orig" != "enabled" ]; then
        log "  ⏭️ 非本模块改动（基线=$_orig），跳过: $pkg"
        return 0
    fi
    # 【子包白名单】用户在 WebUI 单独启用（不禁用）的包
    if [ -n "$keep_key" ]; then
        local keep_val
        keep_val=$(get_keep "$keep_key")
        if [ -n "$keep_val" ]; then
            local k
            for k in $(echo "$keep_val" | tr ',' ' '); do
                if [ "$k" = "$pkg" ]; then
                    # 【修复】白名单包=用户在 WebUI 保留启用：
                    # 不仅“跳过禁用”，还必须确保其处于启用态——
                    # 若此前被 UI 总开关即时路径禁掉（pm disabled），
                    # 此处重新 pm enable 拉回，保证重启后与配置一一对应。
                    if pmx pm list packages -d --user 0 | grep -qF "package:$pkg"; then
                        log "  🔄 白名单包被禁用，恢复启用: $pkg"
                        result=$(pmx_verbose pm enable "$pkg")
                        log "  $result"
                    else
                        log "  ⏭️ 跳过（WebUI 白名单保留）: $pkg"
                    fi
                    return 0
                fi
            done
        fi
    fi
    # 检查包是否存在（对 user 0 可见；已禁用/卸载的也会被 pm list --user 0 过滤掉）
    if ! pmx pm list packages --user 0 | grep -qF "$pkg"; then
        log "  ⏭️ 跳过（不存在或已禁用/卸载）: $pkg"
        return 0
    fi
    # 方法1：pm disable-user --user 0
    result=$(pmx_verbose pm disable-user --user 0 "$pkg")
    if echo "$result" | grep -qiE "new state: disabled|Success"; then
        log "  ✅ disable-user 成功: $pkg"
        kill_pkg_procs "$pkg"
        return 0
    fi
    log "  ⚠️ disable-user 失败: $pkg ($result)"
    # 【2026-10-02 事故】此处曾有"方法2：pm uninstall -k --user 0"fallback，
    # 与手动卸载 thirdkit 致不开机的命令同族（见 coloros.md P0），已移除。
    # 永不卸载：失败只允许继续"停用"，绝不做减法。
    # 方法2：pm disable --user 0（全局禁用，persistent 应用专用兜底）
    # 【v2.0.3】com.coloros.lockassistant 等 persistent 应用无法被 disable-user
    # 禁用（系统立即重新拉起），改用全局 disable + 强杀进程组合。
    result2=$(pmx_verbose pm disable --user 0 "$pkg" 2>&1)
    if echo "$result2" | grep -qiE "new state: disabled|Success"; then
        log "  ✅ pm disable 成功（persistent 兜底）: $pkg"
        # persistent 应用禁用后系统会尝试重启，需多轮强杀
        kill_pkg_procs "$pkg"
        sleep 2
        kill_pkg_procs "$pkg"
        return 0
    fi
    log "  ❌ 两种方法均失败: $pkg ($result2)"
    return 1
}

# 恢复包：只还原"本模块禁用过"的包（基线=enabled 且当前确实被禁用）
# 【v2.3.19-fix 2026-10-12】绝不 install-existing：
#   - 本模块从不执行卸载（P0 铁律）→ 包对 user0 不可见 = 用户自己卸载的，
#     模块无权复活（社区反馈事故：装模块后爱玩机卸载的 App 自行回来）。
#   - 基线 disabled/missing = 用户既存状态，恢复阶段一律不动。
#   仅保留纯"启用"动作（pm enable），不做任何"安装"动作。
enable_pkg() {
    local pkg="$1"
    local orig
    orig=$(orig_state_of "$pkg")
    if [ -z "$orig" ]; then
        # 无本模块改动记录（旧版升级且未走自举 / 从未触碰）→ 保持现状，不恢复
        log "  ⏭️ 无本模块改动记录，保持现状不恢复: $pkg"
        return 0
    fi
    if [ "$orig" != "enabled" ]; then
        log "  ⏭️ 基线为 $orig（用户既存/本机无此包），不恢复: $pkg"
        return 0
    fi
    local live
    live=$(pkg_live_state "$pkg")
    case "$live" in
        enabled)
            log "  ✅ 已启用（跳过）: $pkg"
            return 0 ;;
        missing)
            # 基线本是 enabled，现被用户卸载 → 尊重用户操作，不复活
            log "  ⏭️ 已被用户卸载，不复活: $pkg"
            return 0 ;;
    esac
    # live=disabled 且基线=enabled → 本模块禁的，还原
    local result
    result=$(pmx_verbose pm enable --user 0 "$pkg")
    if echo "$result" | grep -qiE "new state: enabled|Success"; then
        log "  ✅ enable 成功: $pkg"
        return 0
    fi
    log "  ⚠️ pm enable --user 0 失败: $pkg ($result)"
    # persistent 类包：全局 enable 兜底（对应 disable_pkg 的 pm disable 兜底）
    local result2
    result2=$(pmx_verbose pm enable "$pkg" 2>&1)
    if echo "$result2" | grep -qiE "new state: enabled|Success"; then
        log "  ✅ pm enable 成功（persistent 恢复）: $pkg"
        return 0
    fi
    log "  ❌ 两种恢复方法均失败: $pkg ($result2)"
    return 1
}

# ================================================================
# 【v2.0 核心】标准包禁用项数据表
# 格式：key|pkg1,pkg2,...
# 通用循环遍历：is_on(key) 为 true → 禁用全部包（keep 白名单跳过）；
#               否则 → 恢复全部包。
# 【新增禁用项】只需在此表加一行，并在 WebUI FEATURES 加对应条目，
#               无需新增任何逻辑块！
# ================================================================
PKG_TABLE='
disable_health_services|com.oplus.healthservice
disable_network_monitoring|com.oplus.trafficmonitor,com.oplus.dmp
disable_gamespace|com.oplus.games,com.oplus.cosa
disable_wallet_services|com.oplus.pay,com.coloros.securepay
disable_backup_services|com.oplus.wifibackuprestore,com.heytap.cloud
disable_ai_assistants|com.oplus.aimemory,com.oplus.aiunit,com.oplus.aiwidgets,com.oplus.aiwriter,com.oplus.metis,com.oplus.obrain,com.oplus.deepthinker,com.coloros.colordirectservice
disable_voice_assistants|com.oplus.ovoicemanager,com.oplus.ovoicemanager.wakeup,com.heytap.speechassist,com.oplus.ttsaccessibilityengine
disable_theme_services|com.oplus.themestore,com.heytap.themestore,com.oplus.keyguard.clock.magazine,com.oplus.keyguard.clock.gallery,com.oplus.keyguard.clock.graffiti,com.oplus.keyguard.personality.clocks,com.oplus.keyguard.style.widgets,com.heytap.pictorial
disable_network_optimization|com.oplus.networksense,com.oplus.cellularqoe,com.oplus.tai.wifiqoe,com.oplus.tai.borderpresearch,com.oplus.nearcomm
disable_security_services|com.oplus.securitykeyboard,com.coloros.securityguard
disable_media_services|com.oplus.screenrecorder,com.coloros.karaoke,com.oplus.mediacontroller,com.oplus.mediaturbo
disable_system_tools|com.oplus.powermonitor,com.oplus.audiomonitor,com.oplus.logkit,com.oplus.engineermode,com.oplus.crashbox,com.oplus.contentportal,com.oplus.postmanservice,com.oplus.subsys,com.oplus.engineernetwork
disable_speedview|com.coloros.ocs.opencapabilityservice,com.coloros.assistantscreen
disable_quick_search|com.heytap.quicksearchbox
disable_app_recover|com.oplus.apprecover
disable_notification_mgr|com.oplus.notificationmanager
disable_device_link|com.heytap.accessory
disable_device_connect|com.oplus.linker
disable_remote_control|com.oplus.remotecontrol
disable_travel_engine|com.oplus.travelengine
disable_telemetry_cloud|com.heytap.htms,com.heytap.mcs,com.heytap.mydevices,com.oplus.pantanal.ums,com.oppo.ctautoregist,com.oplus.thirdkit
'

# 【v2.3.19-fix】建立/复用包归属基线（必须在任何 disable/enable 之前）
bootstrap_orig_states

# 通用循环：处理标准包禁用项
# 【修复 v2.0.1】不能用 IFS=',' 后再调用 disable_pkg/enable_pkg！
# 原因：pmx/pmx_verbose 内部用 su -c "$*" 传参，"$*" 会以当前 IFS 的
# 第一个字符连接参数。IFS=',' 时 su 收到的命令变成
# "pm,disable-user,pkg" → 全部执行失败，包被误判"跳过"。
# 改用 tr 展开，保持 IFS 为默认值，函数内 "$*" 正常空格连接。
echo "$PKG_TABLE" | while IFS='|' read -r key pkgs; do
    [ -z "$key" ] && continue
    if is_on "$key"; then
        log "[$key] 禁用..."
        for p in $(echo "$pkgs" | tr ',' ' '); do
            disable_pkg "$p" "$key"
        done
    else
        log "[$key] 恢复..."
        for p in $(echo "$pkgs" | tr ',' ' '); do
            enable_pkg "$p"
        done
    fi
done

# ================================================================
# 特殊块 1-8（mount / 进程 / 系统属性，无法数据化，保留手写逻辑）
# 条件统一从 config.json 读取
# ================================================================

# ===================== 1. Logd =====================
# 【v2.3.1】mount 覆盖已由 post-fs-data.sh 在开机早期执行，
# service.sh（late_start）仅负责杀进程 + 设置属性，不再重复 mount。
# 【v2.3.20 审计：删掉 3 个 logd 属性写入】
# 取证方式：这些属性原先的"零读取方"结论不可信 —— /system/bin/logd 已被 dummy(1 字节)
#   bind 覆盖，grep 读到的是空文件（假阴性）。实测临时 umount 后 grep 真实二进制
#   （logd 766224 字节，阳性对照 /dev/socket/logd 命中 1 次）：
#   logd.logpersistd / logd.logpersistd.enable / persist.logd.disabled 均【0 命中】，
#   且全机 lib64 与 init rc 也无读取方 → 属空转，删除。
# 真正起作用的是：bind 覆盖二进制（post-fs-data）+ stop/pkill + ctl.stop（init 控制属性）。

# ===================== metamodule 覆盖补偿（v2.3.30 · COS17 适配） =====================
# 【为什么需要这一段】KernelSU 官方时序（kernelsu.org/guide/metamodule.html）：
#   同一轮 post-fs-data 里，第 4 步跑模块脚本、第 6 步才跑 metamodule 的 metamount.sh。
#   本模块在 post-fs-data.sh 里对 /system/bin/* 做的 bind，会被随后挂上的
#   「KSU /system/bin tmpfs」整体遮蔽：路径重新指到原厂二进制，
#   而 /proc/mounts 里那条 bind 记录【仍然存在】→ 只数挂载条数 = 假绿（本机已复现）。
#   （/system_ext/bin、/vendor/bin 是否同样被遮蔽：未实测，故一并按尺寸复核。）
# 【本段做什么】在本阶段（late_start，晚于 metamount.sh）按【覆盖源尺寸】复核：
#   目标尺寸 ≠ 源尺寸 → 再 bind 一次。幂等：已生效的目标尺寸本来就等于源尺寸。
# 【判据为什么用尺寸】dummy 是空文件（touch 创建 = 0 字节；老版本遗留内容时实测 1 字节），
#   任何真实二进制都不可能这么小；而"挂载条数"会被遮蔽残留污染，不能当生效证据。
#   注意：判据必须拿【实际 dummy 尺寸】比，不能写死 0 或 1（两种值都真实存在）。
# 【范围】只补本模块自己的 4 类共 17 个目标：logd 5 / OTA 2 / 数据采集 6 / WiFi conf 4。
#   mediametrics 绝不在清单内（v2.3.10 关键回归项：bind 它会让 Oboe/AAudio 静音 + ANR）。
# 【WiFi conf 判据不同】模块自带 conf 与原厂同尺寸（431/403 字节、只差 1 个字节），
#   尺寸判据失效 → 改用 LOG_PATH_FLAG 是否为 0 判定。
# 【回滚】uninstall.sh 的 umount 段已覆盖全部目标；重启也会重跑 post-fs-data。
_MF_FIXED=0
_mf_bind_dummy() {
    # $1=目标路径  $2=dummy 源  $3=所属开关（仅用于日志）
    [ -e "$1" ] || return 0
    _mf_ssz=$(stat -c %s "$2" 2>/dev/null); _mf_tsz=$(stat -c %s "$1" 2>/dev/null)
    [ -n "$_mf_ssz" ] && [ -n "$_mf_tsz" ] || return 0
    [ "$_mf_tsz" = "$_mf_ssz" ] && return 0     # 尺寸已等于 dummy = 已生效
    if mount -o bind "$2" "$1" 2>/dev/null; then
        _mf_asz=$(stat -c %s "$1" 2>/dev/null)
        if [ "$_mf_asz" = "$_mf_ssz" ]; then
            log "[MetaFix] 补绑成功 $1（$3）：$_mf_tsz → $_mf_asz 字节"
            _MF_FIXED=$((_MF_FIXED + 1))
        else
            log "[MetaFix] ⚠️ 补绑后尺寸仍不符 $1（$3）：期望 $_mf_ssz 实测 ${_mf_asz:-读取失败}"
        fi
    else
        log "[MetaFix] ❌ 补绑失败 $1（$3），当前尺寸 $_mf_tsz"
    fi
}
_mf_bind_flag0() {
    # $1=目标 conf  $2=覆盖源 conf  $3=所属开关（仅用于日志）
    [ -e "$1" ] || return 0
    grep -qE '^LOG_PATH_FLAG[[:space:]]*=[[:space:]]*0' "$1" 2>/dev/null && return 0
    if mount -o bind "$2" "$1" 2>/dev/null; then
        if grep -qE '^LOG_PATH_FLAG[[:space:]]*=[[:space:]]*0' "$1" 2>/dev/null; then
            log "[MetaFix] 补绑成功 $1（$3）：LOG_PATH_FLAG=$(grep -E 'LOG_PATH_FLAG' "$1" 2>/dev/null | tr -d '\r')"
            _MF_FIXED=$((_MF_FIXED + 1))
        else
            log "[MetaFix] ⚠️ 补绑后 LOG_PATH_FLAG 仍非 0: $1（$3）"
        fi
    else
        log "[MetaFix] ❌ 补绑失败 $1（$3）：LOG_PATH_FLAG=$(grep -E 'LOG_PATH_FLAG' "$1" 2>/dev/null | tr -d '\r')"
    fi
}
_mf_apply() {
    if [ ! -f "$WORK_DIR/dummy" ]; then
        log "[MetaFix] ⚠️ 未找到 $WORK_DIR/dummy，跳过覆盖补偿"
        return 0
    fi
    # 环境取证（只留日志证据，不参与判断）
    _mf_mm="无"; [ -d /data/adb/metamodule ] && _mf_mm="存在"
    log "[MetaFix] 环境: metamodule=$_mf_mm /system/bin 挂载行=$(grep -c ' /system/bin ' /proc/mounts 2>/dev/null || true)"
    if is_on "disable_logd"; then
        for _mf_b in /system/bin/logd /system/bin/logcat /system/bin/logpersist.start /system/bin/logpersist.stop /system/bin/logtagd; do
            _mf_bind_dummy "$_mf_b" "$WORK_DIR/dummy" "disable_logd"
        done
    fi
    if is_on "block_ota"; then
        for _mf_b in /system/bin/update_engine /system/bin/update_engine_client; do
            _mf_bind_dummy "$_mf_b" "$WORK_DIR/dummy" "block_ota"
        done
    fi
    if is_on "disable_data_collection"; then
        for _mf_b in /system_ext/bin/midasd /system_ext/bin/ostatsd /system_ext/bin/ostats_pullerd \
                     /system_ext/bin/ostats_tpd /system_ext/bin/criticallog /vendor/bin/subsystem_ramdump; do
            _mf_bind_dummy "$_mf_b" "$WORK_DIR/dummy" "disable_data_collection"
        done
    fi
    if is_on "disable_wifi_log"; then
        _mf_src_a="$MODDIR/cnss_diag_off.conf"
        _mf_src_b="$MODDIR/cnss_diag_always_on_off.conf"
        _mf_pa="$WORK_DIR/cnss_diag.persist.conf"
        _mf_pb="$WORK_DIR/cnss_diag_always_on.persist.conf"
        [ -f "$_mf_src_a" ] && _mf_bind_flag0 /odm/etc/wifi/cnss_diag.conf "$_mf_src_a" "disable_wifi_log"
        [ -f "$_mf_src_b" ] && _mf_bind_flag0 /odm/etc/wifi/cnss_diag_always_on.conf "$_mf_src_b" "disable_wifi_log"
        [ -f "$_mf_pa" ] && _mf_bind_flag0 /mnt/vendor/persist/wlan/cnss_diag.conf "$_mf_pa" "disable_wifi_log"
        [ -f "$_mf_pb" ] && _mf_bind_flag0 /mnt/vendor/persist/wlan/cnss_diag_always_on.conf "$_mf_pb" "disable_wifi_log"
    fi
    log "[MetaFix] 复核完成：补绑 $_MF_FIXED 个目标（已生效的自动跳过；0 = 无遮蔽或本来就已生效）"
}
_mf_apply

if is_on "disable_logd"; then
    log "[Logd] 启用：杀进程..."
    stop logd 2>/dev/null
    # 警告：pkill -9 -x 为【精确进程名】匹配，不会误伤同名子串进程（区别于 -f 的整命令行匹配）
    pkill -9 -x logd 2>/dev/null
    pkill -9 -x logpersistd 2>/dev/null
    pkill -9 -x logcat 2>/dev/null
    pkill -9 -x logtagd 2>/dev/null
    setprop ctl.stop logd 2>/dev/null
    log "[Logd] 完成"
else
    log "[Logd] 关闭：启动进程..."
    # 二进制恢复靠 post-fs-data.sh 的 umount（本项关闭时不再 bind）
    start logd 2>/dev/null
    log "[Logd] 恢复完成：init.svc.logd=$(getprop init.svc.logd)"
fi

# ===================== 2. OTA 阻断 =====================
if is_on "block_ota"; then
    log "[OTA] 启用：杀进程 + 禁用包..."
    stop update_engine 2>/dev/null
    # 警告：pkill -9 -x 精确名匹配，只终止 update_engine 本体；可还原（关闭开关即恢复）
    pkill -9 -x update_engine 2>/dev/null
    setprop ctl.stop update_engine 2>/dev/null
    # 依据 services.txt：一加Ace5 真实存在的 OTA 相关包
    disable_pkg "com.oplus.ota" "block_ota"
    disable_pkg "com.oplus.sau" "block_ota"
    disable_pkg "com.oplus.cota" "block_ota"
    disable_pkg "com.oplus.romupdate" "block_ota"
    disable_pkg "com.oplus.upgradeguide" "block_ota"
    # 【v2.3.20 审计】删掉 persist.ota.auto_download / persist.sys.recovery_update /
    #   persist.sys.ota.disabled 三个写入：全机 0 读取方（APK dex + lib64 + bin + init rc 全扫）。
    #   真正挡住更新的是「禁包 + 停 update_engine + bind 覆盖二进制」，属性只是装饰。
    log "[OTA] 完成"
else
    log "[OTA] 关闭：启用包 + 启动引擎..."
    enable_pkg "com.oplus.ota"
    enable_pkg "com.oplus.sau"
    enable_pkg "com.oplus.cota"
    enable_pkg "com.oplus.romupdate"
    enable_pkg "com.oplus.upgradeguide"
    # 解除 post-fs-data.sh 中挂载覆盖的二进制与 OTA 目录
    for bin in update_engine update_engine_client; do
        TARGET="/system/bin/$bin"
        umount "$TARGET" 2>/dev/null
    done
    for apk_dir in /system/app/OTA /system/priv-app/OTA /system/app/OplusOTA /system/priv-app/OplusOTA; do
        umount "$apk_dir" 2>/dev/null
    done
    start update_engine 2>/dev/null
    log "[OTA] 恢复完成"
fi

# ===================== 3. 开发者选项保持开启 =====================
# 【参数写反修复】旧实现是 development_settings_enabled=0 + persist.dev.option.lock=1，
#   效果与文案完全相反：每次开机把开发者选项【关掉】再"上锁"
#   → 用户重启后必须手动重开（社区反馈"开发者模式重启总失效"即此因）。
# 【实测证据】本机 /system/framework/*.jar 全部、/system|system_ext|product 的 129 个
#   priv-app APK 均搜不到 "dev.option.lock" 字样，build.prop 也无此键
#   → 该属性在 ColorOS16 上是【无人读取的空属性】，真正生效的只有 settings put 那句。
# 【修正后语义】开启 = 开机确保 development_settings_enabled=1（被系统/OTA 重置后自动拉回），
#   并把历史版本可能留下的 lock=1 清成 0；关闭 = 只清 lock，不碰用户自己的选择。
# 【警告】写的是 Settings.Global（数据库），不改系统分区，随时可还原。
if is_on "lock_developer_options"; then
    log "[DevLock] 启用：保持开发者选项开启..."
    settings put global development_settings_enabled 1 2>/dev/null
    setprop persist.dev.option.lock 0
    log "[DevLock] 完成：dev_enabled=$(settings get global development_settings_enabled 2>/dev/null) lock=$(getprop persist.dev.option.lock)"
else
    log "[DevLock] 关闭：仅清理旧版遗留的 lock 属性（不改用户选择）"
    setprop persist.dev.option.lock 0
    log "[DevLock] 完成：dev_enabled=$(settings get global development_settings_enabled 2>/dev/null)（用户自行设置，本项不干预）"
fi

# ===================== 4. 广告与数据收集屏蔽 =====================
# 【v2.3.20 审计】删掉 5 个 Settings.Global/Secure 键 + 5 个 persist 属性写入：
#   oppo_ad_enabled / oppo_ad_personalization / oppo_experience_plan /
#   oppo_data_collection / device_experience_enabled
#   persist.sys.oplus.ad_enable / persist.sys.oplus.personalized_ad /
#   persist.ad.track / persist.sys.usage_stat_enable / persist.oppo.collect
# 取证：全部 APK 的 dex（含 /my_*）、所有 lib64、所有 bin、所有 init rc —— 均 0 命中。
# 真正生效的是下面 4 个包的 disable_pkg（统计/追踪宿主进程随之消失）。
if is_on "block_ads_and_tracking"; then
    log "[Ads] 启用：禁用统计与追踪宿主..."
      disable_pkg "com.oplus.statistics.rom" "block_ads_and_tracking"
      # 2026-10-02 标签审计：sceneservice=小布指令/场景服务后端（判定表归「小布系列」，非「用户体验计划」）
      # 涉安全支持组件 → 移出广告组，默认不禁（此前误列5包；真实用户体验计划=com.oplus.statistics.rom）
      disable_pkg "com.oplus.onetrace" "block_ads_and_tracking"
      disable_pkg "com.oplus.midas" "block_ads_and_tracking"
      # 警告：质量保护服务（disabletable §10「卸载后暂无影响，但需谨慎处理」类）
      # 是共享进程 com.oplus.midas 的唯一有效宿主（obrain/onetrace 均为同进程声明方），
      # 禁后该 140MB 统计进程无处可依；真机试测 0 崩溃、0 外部绑定、无 PERSISTENT 标志
      # 可还原：uninstall.sh 已收录，卸载模块 pm enable 即恢复；不涉及 onservices 保留清单
      disable_pkg "com.oplus.qualityprotect" "block_ads_and_tracking"
      log "[Ads] 完成"
else
    log "[Ads] 关闭：恢复统计与追踪宿主..."
      enable_pkg "com.oplus.statistics.rom"
      enable_pkg "com.oplus.onetrace"
      enable_pkg "com.oplus.midas"
      enable_pkg "com.oplus.qualityprotect"
      log "[Ads] 恢复完成"
fi

# ===================== 5. 进程查杀 =====================
# 【v2.3.20 审计：本段不再写属性】
# 原来这里也写 persist.sys.preload/monitor/hotstart，与「预加载」开关完全重叠：
# 两个开关抢同一批属性，最终值取决于脚本先后顺序（本段在前、预加载在后），
# 用户关掉其中一个根本不起作用。现按"一个属性只有一个主人"拆分：
#   persist.sys.preload → 归「预加载」开关（system_prop_toggles）
#   monitor / hotstart  → 实测全机零读取方，两边都不再写
# 本段只负责杀进程。
# 警告：pkill -9 -x 精确名匹配（不使用 -f），只杀名单内的 6 个进程名，不会误伤其它进程。
if is_on "kill_redundant_processes"; then
    log "[Procs] 启用：查杀冗余进程..."
    KILL_LIST="smartscene preload sysmonitor hotstart daemondaemon oplusmemchecker"
    for proc in $KILL_LIST; do
        pkill -9 -x "$proc" 2>/dev/null
    done
    log "[Procs] 完成（只杀进程，属性由「预加载」开关管理）"
else
    log "[Procs] 关闭：不再杀进程（进程随下次开机自然恢复；本项不改任何属性）"
fi

# ===================== 6. 预加载 =====================
# 【v2.3.20 审计：9 个属性里只有 1 个有真实读取方】
# 实测扫描范围：/system、/system_ext、/product、/my_* 全部 APK 的 dex
#   + /system|/system_ext|/vendor|/odm 的 bin 与 lib64 + 全部 init rc。
# 命中 0 的属性（写了也没人读，纯空转，已全部删除）：
#   persist.sys.monitor / persist.sys.hotstart / persist.debug.kept /
#   persist.sys.profiler_ms / persist.sys.strictmode.disable /
#   persist.sys.strictmode.visual / persist.traced.enable / persist.traced_perf.enable
# persist.sys.assert.panic 虽被 77 个组件引用，但 init rc 只匹配字面 "true"
#   （/system_ext/etc/init/init.oplus.debug.rc:818），写 0/1 都不触发 → 同样删除。
# 唯一有效：persist.sys.preload（读取方 /system_ext/bin/iopgp）。
# 【原则】开关关闭写回 1（出厂默认），不留任何"看起来像默认"的猜测值。
if is_on "system_prop_toggles"; then
    log "[SysProps] 启用：关闭预加载..."
    setprop persist.sys.preload 0
    log "[SysProps] 完成：preload=$(getprop persist.sys.preload)"
else
    log "[SysProps] 关闭：恢复预加载..."
    setprop persist.sys.preload 1
    log "[SysProps] 恢复完成：preload=$(getprop persist.sys.preload)"
fi

# ===================== 7. 内存/IO 优化 =====================
# 【v2.3.20 审计：删掉 2 个"关≠出厂"的参数】
# ① binder debug_mask：内核默认 0（AOSP drivers/android/binder.c），本机无 init rc 覆盖。
#    原"开"写 0 = 空操作；原"关"写 255 = 打开【全部】Binder 调试日志（反向副作用）。
#    → 两边都不再写，保持内核默认。
# ② dirty_background_ratio：本机 init.rc:1896 固定写 5（实测出厂值）。
#    原"开"写 5 = 空操作；原"关"写 10 反而把出厂 5 改成 10。→ 两边都不再写。
# 【v2.3.21 审计：再删 3 项 —— 空转 / 反向 / 被厂商覆盖】
# ③ swappiness 30 → 删。本机是 zram（内存内 swap 7.5GB，lz4；/proc/swaps 实测），
#    内核文档 admin-guide/sysctl/vm.rst 明确："For in-memory swap, like zram or
#    zswap... values beyond 100 can be considered"。写 30 = 把换出当成贵 3 倍多 →
#    压力下更倾向杀后台，与"保后台"目标【相反】。
#    且厂商 /vendor/bin/init.qcom.post_boot.sh:715/820/4267/4823 每次开机写回 100
#    （实测最终值 100 ≠ 模块目标 30）→ 本来就抢不过。
# ④ compact_unevictable_allowed 0 → 删。出厂 1（mm/Kconfig COMPACT_UNEVICTABLE_DEFAULT
#    default 1，仅 PREEMPT_RT 为 0）。文档：1 = 允许压缩 mlocked 页以换取大块连续内存；
#    0 = 禁止移动 unevictable 页 → 高阶分配成功率下降（GPU/相机需要连续物理页）。
#    本机 mlocked 仅 114MB / 14.85GB → 能省下的极少，而反作用方向明确。
# ⑤ dirty_ratio 10 → 删。出厂 20（mm/page-writeback.c:90 vm_dirty_ratio=20）。
#    实测 Dirty 12~652kB，而 dirty_background_ratio=5（init.rc 出厂）在 0.74GB 就启动
#    后台回写，抢在两个前台阈值（10%=1.48GB / 20%=2.97GB）之前 → 日常永不触及，空转。
# 【保留 2 项】
#   · sched_schedstats=0：关掉 static-key 分支；代价 = sched_stat_* tracepoint 失效
#     （/system/etc/init/atrace.rc:10 打开它就是为这些 tracepoint），perfetto 少数据。
#   · vfs_cache_pressure=50：文档"Decreasing ... causes the kernel to prefer to retain
#     dentry and inode caches"，方向明确、不极端（0 才危险）。
# 【原则】开关关闭必须回到出厂值，不能写一个"看起来像默认"的猜测值。
if is_on "memory_io_optimization"; then
    log "[MemIO] 启用：写入优化参数..."
    echo 0 > /proc/sys/kernel/sched_schedstats 2>/dev/null
    echo 50 > /proc/sys/vm/vfs_cache_pressure 2>/dev/null
    # 【v2.3.21】改为回读校验：原 `echo ... && log "完成"` 是假绿灯
    #   （日志写"完成"，实际值可能被后续厂商脚本覆盖，审计时无法分辨）。
    log "[MemIO] 完成：sched_schedstats=$(cat /proc/sys/kernel/sched_schedstats 2>/dev/null) vfs_cache_pressure=$(cat /proc/sys/vm/vfs_cache_pressure 2>/dev/null)（期望 0 / 50）"
else
    log "[MemIO] 关闭：恢复出厂参数..."
    echo 1 > /proc/sys/kernel/sched_schedstats 2>/dev/null
    echo 100 > /proc/sys/vm/vfs_cache_pressure 2>/dev/null
    log "[MemIO] 恢复完成：sched_schedstats=$(cat /proc/sys/kernel/sched_schedstats 2>/dev/null) vfs_cache_pressure=$(cat /proc/sys/vm/vfs_cache_pressure 2>/dev/null)（期望 1 / 100）"
fi

# ===================== 8. 额外内核优化（v2.3.22 已移除该开关） =====================
# 【为什么删】v2.3.21 实测证实本段唯一写入（THP enabled=never）是空转：
#   厂商 /vendor/bin/init.kernel.post_boot.sh:261 自己就写 never（注释原文
#   "# We do not use THP"），且该脚本在 service.sh 之后执行 → 模块写同值又被覆盖，
#   开关开/关对系统实际行为没有任何区别（关分支写 madvise 也会被厂商改回 never）。
#   实证：把开关关掉重启，终值仍是 [never]。
# 【已删的两项】printk（console=ttynull，零收益且抬高 minimum_loglevel）与
#   THP defrag（厂商 post_boot.sh:263 已写 never）。
# 【不再写入任何内核参数】本模块现只保留「内存优化」开关的 2 项。
# 【旧配置兼容】老版本 config.json 里的 extra_kernel_optimization 键由 WebUI 的
#   sanitizeConfig() 在加载/导入时自动清除；service.sh 不读它，留着也无副作用。
# 【回滚】uninstall.sh 仍写回 THP=never（旧版残留兜底，幂等，never 即出厂终值）。

# ===================== 8b.（已移除）=====================
# 【v2.3.9 移除 MGLRU 开关】实测 /proc/config.gz 带 CONFIG_LRU_GEN=y + CONFIG_LRU_GEN_ENABLED=y，
#        即本内核【出厂 MGLRU 就是开着的】(0x0003)；post-fs-data.sh 基线日志在 service.sh 执行前实测 =0x0003。
#        原开关"开"写 0x7 被内核裁到 0x0003（与出厂相同 = 无变化），"关"写 0x0000 却比出厂更激进 = 纯反向降级。
#        且 config 缺 key 时 is_on 返回 false → 自动走关闭分支，全新安装首启必触发
#        （v2.3.8 实测日志 02:11:02 已实际发生过一次降级）。
#        故本模块【完全不再写入 /sys/kernel/mm/lru_gen/*】，保持出厂状态。
#        uninstall.sh 保留一行 echo 0x0003 作为从 v2.3.8 升级的兜底（幂等 = 出厂值）。

# ===================== 8c. 去温控内核层（⚠️ 高风险 · 白名单 · 可还原） =====================
# 【原理·档①】每次开机把【白名单】温控 zone 置 disabled、限频/降亮阀门【先快照后清零】。
#        白名单只含 CPU/GPU/表面温感（含 ColorOS 分层拟合温感 shell_front/frame/back）；
#        bcl / ibat / usb / PMIC / 充电 / Modem / 相机 等 73 个安全 zone 一律不碰。
# 【⚠️ 2026-12-13 实测后定位（Ace5/COS16）：本档对实际降频无效，保留仅作兜底】
#        实测该机型 /sys/class/thermal/cooling_device* 与 cpufreq 的绑定数为 0
#        （无 cooling_device 的 device 链接到 policy），thermal-engine 也无规则句柄；
#        禁用 zone/清零阀门后，满载仍按 Oplus 档位表掉 L2/L3。
#        真正的降频闸门是 /odm/etc/temperature_profile/sys_thermal_control_config.xml，
#        由 post-fs-data.sh 的【档③】在开机时 bind 中和。本档保留的原因：对绑定数非 0 的
#        机型仍可能有效，且改动面为零风险；【不要】据此认为它是"去温控的开关"。
# 【警告】解除温控后机身与电池持续高温，长期使用加速电池老化、存在鼓包风险；
#        tsens 临界硬件断电与 PMIC OCP 属硬件层，本块无法也无意关闭。
#        oiface/horae 本体在 onservices 白名单内，本模块【不禁用任何温控进程】（档②仅软抑制属性，
#        见 post-fs-data.sh）。
# 【回滚】sysfs 每次开机重置 → 关闭本项重启即恢复；
#        卸载模块时 uninstall.sh 第 4b 节立即恢复（zone 回 enabled + 阀门按快照回写 + 档③ umount）。
_thermal_apply() {
    _zn=0
    for z in /sys/class/thermal/thermal_zone*; do
        _t=$(cat "$z/type" 2>/dev/null) || continue
        case "$_t" in
            cpu-*|cpuss-*|gpuss-*|shell_front|shell_frame|shell_back|skin-msm-therm)
                if echo disabled > "$z/mode" 2>/dev/null; then _zn=$((_zn+1)); fi ;;
        esac
    done
    _cn=0
    for c in /sys/class/thermal/cooling_device*; do
        _t=$(cat "$c/type" 2>/dev/null) || continue
        case "$_t" in
            cpufreq-*|cpu-cluster*|cpu-hotplug*|pause-cpu*|thermal-pause-*|thermal-cluster-*|gpu|gpu-dump-skip-cdev|devfreq-*|panel0-backlight|display-fps|ddr-cdev)
                if echo 0 > "$c/cur_state" 2>/dev/null; then _cn=$((_cn+1)); fi ;;
        esac
    done
}
if is_on "disable_thermal_control"; then
    log "[Thermal] 去温控启用：快照 cooling → 白名单 zone 禁用 + 阀门清零..."
    SNAP="$WORK_DIR/thermal_cooling_snapshot.txt"
    : > "$SNAP.tmp" 2>/dev/null
    for c in /sys/class/thermal/cooling_device*; do
        _i=${c##*cooling_device}
        _v=$(cat "$c/cur_state" 2>/dev/null) || continue
        echo "$_i=$_v" >> "$SNAP.tmp"
    done
    mv "$SNAP.tmp" "$SNAP" 2>/dev/null
    _thermal_apply
    log "[Thermal] 首轮 zone=$_zn cooling=$_cn，5 秒后复核一轮（防温控服务回写）..."
    sleep 5
    _thermal_apply
    # 【v2.3.30】72 只是 COS16 上的白名单 zone+cooling 命中数，不同机型/内核温控节点数不同，
    #   写死会误报"没生效"。改为只记录本次实际命中数，判据看 _zn/_cn 是否 >0。
    log "[Thermal] 复核轮 zone=$_zn cooling=$_cn；快照行数=$(wc -l < "$SNAP" 2>/dev/null) (无固定期望值；COS16 实测命中 72，仅供对照，判据 = _zn>0 且 _cn>0)"
else
    log "[Thermal] 关闭：zone/阀门由开机默认值自然恢复；oiface 属性回写见 post-fs-data.sh"
fi

# ===================== 进程枚举：三路取证（v2.3.32） =====================
# 【为什么不能只用 pidof，也不能只用 pkill/pgrep -x】2026-11-17 一加 Ace5（COS16）实测：
#   ① pidof 按 /proc/PID/cmdline 的 argv[0] 匹配。mediametrics 的 cmdline 实测为
#      "media.metrics diametrics" → `pidof mediametrics` 空，`pidof media.metrics` = 2814。
#      更严重的是它【时变】：同一 pid 2814，开机时 service.log 里 pidof 拿得到，
#      数小时后同一条命令返回空（进程启动后改写了 cmdline）→ 单靠 pidof 判存活会漏。
#   ② pgrep -x / pkill -x 按 comm 匹配，而内核把 comm 固定截断到 15 字符：
#      `pkill -CONT -x hwservicemanager` rc=1（16 字符）而 `-x hwservicemanage` rc=0；
#      因此 `pkill -9 -x subsystem_ramdump`（18 字符）永远匹配不到任何进程 = 死代码。
#      另外 vold/netd/installd 的 comm 实测是 "Binder:vold" 这类，`pgrep -x vold` 也是空。
#   ③ 结论：三种方法各有盲区，必须三路合并取并集。
#      本函数只用 read < /proc/*/comm（无 fork），862 个进程实测 < 1 秒。
_dc_scan() {
    # 用法：_dc_scan <名字>...  结果写进 $_DC_SCAN（"pid:name" 空格分隔）
    _DC_SCAN=""
    [ $# -gt 0 ] || return 0
    _dc_acc=""
    _dc_pre=""
    for _n in "$@"; do
        _dc_pre="$_dc_pre $(printf '%.15s' "$_n")"
        # 路1：init 自己的权威 pid
        _p=$(getprop "init.svc_debug_pid.$_n" 2>/dev/null)
        case "$_p" in ''|*[!0-9]*) _p="" ;; esac
        [ -n "$_p" ] && _dc_acc="$_dc_acc $_p:$_n"
        # 路2：pidof（匹配 cmdline 的 argv[0]）
        for _q in $(pidof "$_n" 2>/dev/null); do
            case "$_q" in ''|*[!0-9]*) continue ;; esac
            _dc_acc="$_dc_acc $_q:$_n"
        done
    done
    # 路3：遍历 /proc 比对 comm（按 15 字符前缀，与内核截断口径一致）
    for _d in /proc/[0-9]*; do
        _pid=${_d#/proc/}
        case "$_pid" in ''|*[!0-9]*) continue ;; esac   # 排除 /proc/<pid>_xxx 之类非纯数字项
        [ "$_pid" = "$$" ] && continue
        _c=""
        read -r _c < "$_d/comm" 2>/dev/null || continue
        [ -n "$_c" ] || continue
        case "$_dc_pre " in
            *" $_c "*) ;;
            *) continue ;;
        esac
        for _n in "$@"; do
            if [ "$_c" = "$(printf '%.15s' "$_n")" ]; then
                _dc_acc="$_dc_acc $_pid:$_n"
                break
            fi
        done
    done
    _DC_SCAN=$(echo $_dc_acc | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ')
}

# ===================== 9. 数据回传与采集守护（v2.3.8 新增，v2.3.10 移除 mediametrics） =====================
# 【分工】bind 空文件由 post-fs-data.sh 在开机早期完成；本段在 late_start
#        负责杀掉【bind 之前就已启动】的残留进程，并复核最终状态。
# 【为什么必须补杀】实测 KSU 执行 post-fs-data.sh 约在开机 +71 秒，
#        criticallog 属 class main，此之前可能已经启动。
#        bind 只挡【未来的】exec，挡不住【已经在跑】的进程。
# 【警告】pkill -9 -x 是【精确名匹配】，不会误伤 system_server / surfaceflinger
#        等前缀相同的关键进程；目标 6 个名字均不在本模块硬止损黑名单内。
# 【v2.3.10 为什么不再杀 mediametrics】它是 AOSP media.metrics 服务的实现进程。
#        杀掉 + bind 后服务永不回来 → Oboe/AAudio 应用（如节拍器）建流时
#        libmediametrics::BaseItem::submitBuffer 会阻塞等服务 → 无声 + ANR。
#        实证 /data/anr/anr_29538_2026-09-27-02-26-14-440，详见 post-fs-data.sh 注释。
# 【onservices.txt 豁免 · opt-in 默认关】撞表目标（豁免点名）：midasd / ostatsd / ostats_pullerd / ostats_tpd / criticallog / subsystem_ramdump
#        —— 六者全部在 onservices.txt 开机自启保留表中，仅当 disable_data_collection 被用户显式开启
#        （默认 false，config 缺键即 false）才对其 pkill；属用户声明式豁免，非遗漏。
#        kill_redundant_processes 六目标（smartscene preload sysmonitor hotstart daemondaemon
#        oplusmemchecker）经查均不在 onservices.txt 表内，无需豁免。
if is_on "disable_data_collection"; then
    log "[DataCollection] 杀残留进程 + 复核..."
    # 警告：目标仅限下列 6 个采集/转储进程，可还原（关闭开关重启即恢复）。
    # 【v2.3.32】不再用 pkill -9 -x：comm 被内核截断到 15 字符，
    #   subsystem_ramdump(18 字符) 永远匹配不到；且旧代码没检查 pkill 返回码，
    #   日志会无条件打「已终止」= 假绿。改为先三路枚举 pid 再 kill -9 <pid>
    #   （按 pid 精确，无名字匹配误伤风险）。
    _dc_scan midasd ostatsd ostats_pullerd ostats_tpd criticallog subsystem_ramdump
    _dc_killed=0
    for _e in $_DC_SCAN; do
        _dp=${_e%%:*}; _dn=${_e##*:}
        if kill -9 "$_dp" 2>/dev/null; then
            log "  🔪 已终止残留进程: $_dn (pid=$_dp)"
            _dc_killed=$((_dc_killed + 1))
        else
            log "  ⚠️ 终止失败（进程可能已自行退出）: $_dn (pid=$_dp)"
        fi
    done
    [ "$_dc_killed" = "0" ] && log "  （本阶段未发现残留进程）"
    log "[DataCollection] init.svc 复核 midasd=[$(getprop init.svc.midasd 2>/dev/null)] ostatsd=[$(getprop init.svc.ostatsd 2>/dev/null)] criticallog=[$(getprop init.svc.criticallog 2>/dev/null)] (期望 stopped 或空，绝不能 running)"
    sleep 1
    _dc_scan midasd ostatsd ostats_pullerd ostats_tpd criticallog subsystem_ramdump
    log "[DataCollection] 残留进程数=$(echo $_DC_SCAN | wc -w) (期望 0；三路取证 = init.svc_debug_pid + pidof + /proc comm，不用单一 pidof)"
    _dc_scan mediametrics
    _mm_e=${_DC_SCAN%% *}
    _mm_pid=${_mm_e%%:*}
    log "[DataCollection] mediametrics 检查（本模块【不禁用】此项，bind 它会让音频建流阻塞）: init.svc=[$(getprop init.svc.mediametrics 2>/dev/null)] debug_pid=[$(getprop init.svc_debug_pid.mediametrics 2>/dev/null)] pid=${_mm_pid:-未取到} (COS16 实测 running；COS17 实测 init.svc 为空 = 该服务未启动，属系统行为，不是本模块造成)"
    log "[DataCollection] 完成"
else
    log "[DataCollection] 关闭：post-fs-data.sh 已 umount，二进制恢复原始；拉起 class main 服务..."
    # criticallog 是 class main 自启服务，被本模块停过后重新拉起。
    # mediametrics 不在禁用清单内（v2.3.10），此处仅做兜底拉起，失败无害。
    # midasd/ostats* 是 disabled + 属性触发，下一次属性变化或重启时自动恢复。
    start criticallog 2>/dev/null
    start mediametrics 2>/dev/null
    log "[DataCollection] 恢复完成"
fi

# ===================== 17. 主题 =====================
# 【v2.3.20 审计：整段删除】
# 原代码只写 persist.sys.lockscreen_magazine 0/1，实测该属性全机 0 读取方
# （APK dex 含 /my_*、lib64、bin、init rc 全扫）。主题相关能力全部由 PKG_TABLE
# 里的 8 个包（themestore / keyguard.clock.* / pictorial）承担，与属性无关。
# 【原则】没有读取方的属性一律不写，避免开关"看起来做了很多事"。

# ================================================================
# 二级分组总开关（31-32）
# 子项开关优先：总开关 on 时仅禁子项也为 on 的包；
#               总开关 off 时仅恢复子项也为 off 的包。
# ================================================================

# 设置相关（组内 6 个子项）
# 【v2.1.1】keep_key 传子项自身 key（如 disable_app_recover）而非总开关 key：
# WebUI 子包"恢复"操作写入的是子项 key 的 _keep 字段（如 disable_app_recover_keep），
# 若传 disable_settings_related 会导致服务端重启后读不到白名单，误禁用户保留的包。
if is_on "disable_settings_related"; then
    log "[SettingsRelated] 禁用..."
    is_on "disable_app_recover" && disable_pkg "com.oplus.apprecover" "disable_app_recover"
    is_on "disable_notification_mgr" && disable_pkg "com.oplus.notificationmanager" "disable_notification_mgr"
    is_on "disable_remote_control" && disable_pkg "com.oplus.remotecontrol" "disable_remote_control"
    is_on "disable_travel_engine" && disable_pkg "com.oplus.travelengine" "disable_travel_engine"
    is_on "disable_device_link" && disable_pkg "com.heytap.accessory" "disable_device_link"
    is_on "disable_device_connect" && disable_pkg "com.oplus.linker" "disable_device_connect"
else
    log "[SettingsRelated] 恢复..."
    ! is_on "disable_app_recover" && enable_pkg "com.oplus.apprecover"
    ! is_on "disable_notification_mgr" && enable_pkg "com.oplus.notificationmanager"
    ! is_on "disable_remote_control" && enable_pkg "com.oplus.remotecontrol"
    ! is_on "disable_travel_engine" && enable_pkg "com.oplus.travelengine"
    ! is_on "disable_device_link" && enable_pkg "com.heytap.accessory"
    ! is_on "disable_device_connect" && enable_pkg "com.oplus.linker"
fi

# 屏幕服务（组内 2 个子项）
if is_on "disable_screen_services"; then
    log "[ScreenServices] 禁用..."
    is_on "disable_speedview" && disable_pkg "com.coloros.ocs.opencapabilityservice" "disable_speedview"
    is_on "disable_quick_search" && disable_pkg "com.heytap.quicksearchbox" "disable_quick_search"
else
    log "[ScreenServices] 恢复..."
    ! is_on "disable_speedview" && enable_pkg "com.coloros.ocs.opencapabilityservice"
    ! is_on "disable_quick_search" && enable_pkg "com.heytap.quicksearchbox"
fi

# ===================== 挂载复核（开机后最终证据） =====================
# 【B 自检】本脚本跑在 late_start（实测开机 +71~93 秒）。
#           wifiserver 的 cp 在【开机 +10 秒】就已完成 → 本段读到的 persist
#           副本是【cp 之后、模块 bind 之后】的最终状态，就是最终证据。
#           首次刷入实测：/odm=0 但 persist=1（当时只盖了 /odm，已修复）。
#           修复后两者都应为 0，挂载数应为 4。
# 本段全部为【只读】观察（grep /proc/mounts、读文件、ls -Z、getprop），
#           不产生任何副作用，也不执行任何 mount/pkill/pm。
# 4 个 WiFi dump 属性首版【不修改】，仅记录观测值用于排查线索。
log "[复核][WiFi] /proc/mounts 挂载数=$(grep -c cnss_diag /proc/mounts 2>/dev/null || true) (期望 4 = /odm 2 + persist 2)"
log "[复核][WiFi] /odm 源 LOG_PATH_FLAG=$(grep -E 'LOG_PATH_FLAG' /odm/etc/wifi/cnss_diag.conf 2>/dev/null | tr -d '\r') (期望 = 0)"
log "[复核][WiFi] persist 副本 LOG_PATH_FLAG=$(grep -E 'LOG_PATH_FLAG' /mnt/vendor/persist/wlan/cnss_diag.conf 2>/dev/null | tr -d '\r') (期望 = 0 ← 决定性证据)"
log "[复核][WiFi] persist always_on LOG_PATH_FLAG=$(grep -E 'LOG_PATH_FLAG' /mnt/vendor/persist/wlan/cnss_diag_always_on.conf 2>/dev/null | tr -d '\r') (期望 = 0)"
log "[复核][WiFi] 写入目录 /data/vendor/wifi/logs: 文件数=$(ls -A /data/vendor/wifi/logs 2>/dev/null | wc -l) 占用=$(du -sh /data/vendor/wifi/logs 2>/dev/null | cut -f1)"
FB_VAL=$(grep -E 'LOG_PATH_FLAG' /data/vendor/wifi/cnss_diag.conf 2>/dev/null | tr -d '\r')
log "[复核][WiFi] 路径3 fallback 配置 /data/vendor/wifi/cnss_diag.conf=${FB_VAL:-未创建（系统本无此文件）} (期望 = 0)"
log "[复核][WiFi] 写入目录 tmpfs: logs=$(grep -c ' /data/vendor/wifi/logs ' /proc/mounts 2>/dev/null || true) wlan_logs=$(grep -c ' /data/vendor/wifi/wlan_logs ' /proc/mounts 2>/dev/null || true) buffered=$(grep -c ' /data/vendor/wifi/buffered_wlan_logs ' /proc/mounts 2>/dev/null || true) (期望 1/1/1 = 写入只进内存)"
log "[复核][WiFi] 启动状态 wifidriverlog_on=[$(getprop init.svc.wifidriverlog_on 2>/dev/null)] always_on=[$(getprop init.svc.wifidriverlog_always_on 2>/dev/null)] (期望 空或 stopped，绝不能是 running。注：空 = 该 service 从未被 start/stop 引用过，不代表未注册)"
log "[复核][WiFi] 触发条件 qms_setting=$(getprop persist.sys.oplus.wifi.qms_setting 2>/dev/null) assert_panic=$(getprop persist.sys.assert.panic 2>/dev/null) debuglog_config=$(getprop persist.sys.debuglog.config 2>/dev/null) firmware_log=$(getprop sys.oplus.wifi.connect.firmware_log 2>/dev/null) (期望 qms=0/panic=0 = 未触发)"
log "[复核][WiFi] 属性观测 fulldump=$(getprop persist.sys.oplus.wifi.fulldump.enable) minidump=$(getprop ro.oplus.wifi.minidump.enable.state)"
log "[复核][BtLog] /proc/mounts 挂载数=$(grep -c 'bluetooth/logs' /proc/mounts 2>/dev/null || true) (期望 1)"
log "[复核][BtLog] 目录上下文=$(ls -Zd /data/misc/bluetooth/logs 2>/dev/null || echo 读取失败) (期望 bluetooth_logs_data_file)"
log "[复核][BtLog] tmpfs 内文件数=$(ls -A /data/misc/bluetooth/logs 2>/dev/null | wc -l) (>0 正常：BT 在 tmpfs 内新建，磁盘旧日志已被遮蔽)"
# 【v2.3.30】挂载条数不再当生效判据：装了 metamodule 时，被 tmpfs 遮蔽的 bind 记录
#   仍留在 /proc/mounts（本机复现）→ 条数=6 也可能完全没生效。生效判据改为「尺寸 == dummy」。
log "[复核][DataCollection] bind 挂载数=$(grep -cE ' /(system_ext/bin/(midasd|ostatsd|ostats_pullerd|ostats_tpd|criticallog)|vendor/bin/subsystem_ramdump) ' /proc/mounts 2>/dev/null || true) (期望 6 = 无 metamodule 时的正常值；⚠️ 被遮蔽后条数仍为 6，故本行只作参考，不作判据)"
_dc_dummy=$(stat -c %s "$WORK_DIR/dummy" 2>/dev/null)
_dc_sz=""
for _dc_b in /system_ext/bin/midasd /system_ext/bin/ostatsd /system_ext/bin/ostats_pullerd /system_ext/bin/ostats_tpd /system_ext/bin/criticallog /vendor/bin/subsystem_ramdump; do
    _dc_sz="$_dc_sz $(basename "$_dc_b")=$(stat -c %s "$_dc_b" 2>/dev/null || echo 缺)"
done
log "[复核][DataCollection] 覆盖生效判据: 尺寸${_dc_sz} (全部 == dummy ${_dc_dummy:-?} 字节才算生效；COS16 实测原值 midasd=2029056 criticallog=81728，仅供对照)"
log "[复核][DataCollection] mediametrics 未被覆盖: size=$(stat -c %s /system/bin/mediametrics 2>/dev/null) 挂载=$(grep -c ' /system/bin/mediametrics ' /proc/mounts 2>/dev/null || true) (判据 = 挂载 0 且尺寸 != dummy 尺寸 ${_dc_dummy:-?} 字节；实测原值 COS16=18568 / COS17=18648，随版本变，勿写死) init.svc=[$(getprop init.svc.mediametrics 2>/dev/null)] (空或 running 均正常：COS16 实测 running / COS17 实测空，该服务未启动属系统行为；唯一判据 = 未被 bind，bind 才会让 AAudio/Oboe 无声+ANR)"
log "[复核][DataCollection] init.svc midasd=[$(getprop init.svc.midasd 2>/dev/null)] ostatsd=[$(getprop init.svc.ostatsd 2>/dev/null)] ostats_pullerd=[$(getprop init.svc.ostats_pullerd 2>/dev/null)] ostats_tpd=[$(getprop init.svc.ostats_tpd 2>/dev/null)] criticallog=[$(getprop init.svc.criticallog 2>/dev/null)] (期望 stopped 或空，绝不能 running)"
_dc_scan midasd ostatsd ostats_pullerd ostats_tpd criticallog subsystem_ramdump
log "[复核][DataCollection] 残留进程数=$(echo $_DC_SCAN | wc -w) (期望 0；三路取证，见 _dc_scan 注释：pidof 会因进程改写 cmdline 而时隐时现，pkill/pgrep -x 会因 comm 截断 15 字符而失明)"
# 【v2.3.11】期望值随开关动态：以前这里写死"期望 8"，父开关关闭走"恢复"分支时
# 日志会打成 "状态=0 (期望 8)"，看着像禁用失败，实际是按配置正常恢复 → 误报。
_tel_on=0; is_on "disable_telemetry_cloud" && _tel_on=1
_tel_pat='heytap.htms|heytap.mcs|heytap.mydevices|pantanal.ums|ctautoregist|oplus.thirdkit'
_tel_now=$(pm list packages -d --user 0 2>/dev/null | grep -cE "$_tel_pat" || true)
# 【v2.3.15】期望值还必须扣除 WebUI 白名单：用户在 WebUI 单独启用的子包
# 本就不该被禁用。不扣的话，只要 _keep 非空，这行就永远打成
# "状态=6 (期望 8)" —— 看着像禁用失败，实际完全正确 → 又是误报。
_tel_total=$(pm list packages --user 0 2>/dev/null | grep -cE "$_tel_pat" || true)
_tel_exp="$_tel_total"
if [ "$_tel_on" = "1" ]; then
    _tel_keep=$(get_keep "disable_telemetry_cloud")
    if [ -n "$_tel_keep" ]; then
        for _tk in $(echo "$_tel_keep" | tr ',' ' '); do
                case " com.heytap.htms com.heytap.mcs com.heytap.mydevices com.oplus.pantanal.ums com.oppo.ctautoregist com.oplus.thirdkit " in
                *" $_tk "*) _tel_exp=$((_tel_exp-1)) ;;
            esac
        done
    fi
    if [ -n "$_tel_keep" ]; then
        log "[复核][Telemetry] disable_telemetry_cloud 关键包状态=$_tel_now (期望 $_tel_exp = 已安装 $_tel_total - WebUI白名单 $_tel_keep)"
    else
        log "[复核][Telemetry] disable_telemetry_cloud 关键包状态=$_tel_now (期望 $_tel_exp = 已安装 $_tel_total 全部禁用)"
    fi
else
    log "[复核][Telemetry] disable_telemetry_cloud 关键包状态=$_tel_now (期望 0 = 父开关已关，按配置正常恢复)"
fi

# ===================== 写入状态 =====================
# 【v2.1.2】写入完成标记：WebUI 检测前先读此文件判断 service.sh 是否已跑完。
# 避免"开机后 WebUI 立即 verifyCmd、service.sh 还在逐一禁用"导致的时序误报。
echo "last_run=$(date '+%Y-%m-%d %H:%M:%S')" > "$WORK_DIR/service_status.log"
echo "status=ok" >> "$WORK_DIR/service_status.log"
log "========== service.sh 执行完毕 =========="
