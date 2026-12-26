#!/system/bin/sh
# ================================================================
# ColorOS 优化模块 - 公共函数库（lib/common.sh）
# 由 service.sh / post-fs-data.sh / boot-completed.sh 在顶部 source。
# uninstall.sh 保持自包含（卸载时模块目录可能残缺，不依赖本文件）。
#
# 使用约定（调用方在 source 前设置）：
#   MODDIR=${0%/*}
#   WORK_DIR          默认 /data/adb/logd_disabler
#   CONFIG            默认 /data/adb/coloros_optimize/config.json
#   LOG_FILE          日志文件（必填，否则 log 不写）
#   LOG_TS_MODE       date（默认，YYYY-MM-DD HH:MM:SS）| uptime（post-fs-data 用）
#   KSU_BIN           ksud 路径（默认 /data/adb/ksu/bin/ksud；沙箱测试可覆盖）
# 调用时机：
#   detect_late_load_root  → 设置 LATE_LOAD_ROOT=0/1
#   init_pmx               → 探测 su 并设置 PMX_USE_SU=0/1
# ================================================================

# 统一路径：调用方不得再各自硬编码（允许外部先设置同名变量覆盖，沙箱测试用）
: "${WORK_DIR:=/data/adb/logd_disabler}"
: "${CONFIG:=/data/adb/coloros_optimize/config.json}"
: "${PROP_PREFIX:=persist.sys.coloros16_optimize_gui.}"
: "${KSU_BIN:=/data/adb/ksu/bin/ksud}"
CONFIG_FILE="$CONFIG"   # 兼容历史变量名（post-fs-data / boot-completed / CI 曾用）

# ---- 日志 ----
log() {
    if [ "${LOG_TS_MODE:-date}" = "uptime" ]; then
        printf '[+%05ss] %s\n' "$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)" "$1" >> "$LOG_FILE"
    else
        printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$LOG_FILE"
    fi
}

# ---- 配置读取（config.json 由 WebUI 唯一写入；缺文件时回退旧 persist 属性） ----
is_on() {
    if [ -f "$CONFIG" ]; then
        grep -qE "[\"']${1}[\"'][[:space:]]*:[[:space:]]*true" "$CONFIG" 2>/dev/null && return 0
        return 1
    fi
    [ "$(getprop ${PROP_PREFIX}${1} 2>/dev/null)" = "true" ] && return 0
    return 1
}

# 判断开关是否被【显式关闭】（键不存在 = 默认开）
# 仅用于「默认启用」项（当前只有 bootfix_masterkey）。与 WebUI FEATURES defaultOn 一一对应。
is_off() {
    grep -qE "[\"']${1}[\"'][[:space:]]*:[[:space:]]*false" "$CONFIG" 2>/dev/null
}

# 读取 keep 白名单（逗号分隔字符串），无则返回空
get_keep() {
    grep -E "[\"']${1}_keep[\"'][[:space:]]*:[[:space:]]*" "$CONFIG" 2>/dev/null \
        | sed -E 's/.*: *"([^"]*)".*/\1/' | head -1
}

# ---- 临时 root（late-load）判定 ----
# KernelSU 晚加载模式（免刷机临时 root / late-load）运行脚本时由 ksud 注入
#   KSU_LATE_LOAD=1 与 KSU_RUNTIME_MODE=late-load（上游 module.rs get_common_script_envs，
#   2026-12-26 核对源码；late-load 真机未实测，本机为持久 LKM）。
# 【为什么门控】临时 root 冷重启即回无 root，模块脚本不再运行 →
#   写进系统的持久状态（pm disable / persist 属性 / Settings.Global）无法自动回滚，
#   只能重新越狱或刷 recovery 恢复。故临时 root 下跳过所有持久化写入段，
#   只保留 bind / sysctl / kill 等瞬态优化（重启自然失效）。
# 判定失败（环境变量未注入且 ksud 查不到）按持久 root 处理，保持原行为不猜。
is_late_load_root() {
    [ "${KSU_LATE_LOAD:-}" = "1" ] && return 0
    [ "${KSU_RUNTIME_MODE:-}" = "late-load" ] && return 0
    if [ -x "${KSU_BIN:-/data/adb/ksu/bin/ksud}" ]; then
        "${KSU_BIN:-/data/adb/ksu/bin/ksud}" debug info 2>/dev/null | grep -qE 'late_load: true|runtime_mode: late-load' && return 0
    fi
    return 1
}
detect_late_load_root() {
    LATE_LOAD_ROOT=0
    if is_late_load_root; then LATE_LOAD_ROOT=1; fi
}

# ---- pm 访问路径（su 提升探测 + 调用封装） ----
# 【关键修复 2】service.sh 由 ksud 以 ksu 域执行，直接调用 pm 时 servicemanager
#   拒绝 ksu 域 find package 服务（"cmd: Can't find service: package" / 输出为空）。
#   模块内所有 pm/cmd 调用统一走 pmx()，优先 su 提升，失败回退直接调用。
init_pmx() {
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
}

# 静默执行（丢弃 stderr，用于状态检查）
# 【修复 v2.0.1】函数内强制 IFS 为默认值再拼接 "$*"：
# 防止调用方残留的 IFS（如通用循环曾用 IFS=','）导致 su -c 收到 "cmd,package,..." 损坏命令。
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

# ---- 开关键表（shell 侧唯一列表；与 WebUI assets/features.js 对拍，见 .ci/check_spec.js） ----
# 全部 38 个开关 key（含 2 个总开关），与 WebUI FEATURES 一一对应
# 历史：v2.3.8 新增数据回传/遥测等 3 项（32 → 35）；v2.3.9 移除 MGLRU（35 → 34，注释未随实际计数更新）
#       v2.3.23 新增第三方 SDK 遥测拦截 1 项（block_sdk_telemetry）
#       v2.3.29 新增开机崩溃修复 1 项（bootfix_masterkey，默认 true，见 DEFAULT_ON_KEYS）
ALL_KEYS="disable_logd block_ota lock_developer_options block_ads_and_tracking kill_redundant_processes system_prop_toggles memory_io_optimization disable_health_services disable_network_monitoring disable_gamespace disable_wallet_services disable_backup_services disable_ai_assistants disable_voice_assistants disable_theme_services disable_network_optimization disable_security_services disable_media_services disable_system_tools disable_speedview disable_quick_search disable_app_recover disable_notification_mgr disable_device_link disable_device_connect disable_remote_control disable_travel_engine disable_settings_related disable_screen_services disable_wifi_log disable_bluetooth_log disable_data_collection disable_telemetry_cloud disable_thermal_control block_cloud_hosts block_scene_hosts block_sdk_telemetry bootfix_masterkey"

# keep 白名单 key（有子包的功能）
KEEP_KEYS="block_ota_keep block_ads_and_tracking_keep disable_health_services_keep disable_network_monitoring_keep disable_gamespace_keep disable_wallet_services_keep disable_backup_services_keep disable_ai_assistants_keep disable_voice_assistants_keep disable_theme_services_keep disable_network_optimization_keep disable_security_services_keep disable_media_services_keep disable_system_tools_keep disable_speedview_keep disable_quick_search_keep disable_app_recover_keep disable_notification_mgr_keep disable_device_link_keep disable_device_connect_keep disable_remote_control_keep disable_travel_engine_keep disable_telemetry_cloud_keep"

# 默认启用（=true）的开关键：config 生成时兜底写 true；不在 ALL_KEYS 里当普通 false 处理。
DEFAULT_ON_KEYS="bootfix_masterkey"
