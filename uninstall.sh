#!/system/bin/sh
# ============================================================
# ColorOS 优化 卸载回滚脚本（uninstall.sh）
# - 按归属基线恢复被禁用的包（仅 pm enable；绝不 install-existing —— v2.3.19-fix）
# - 恢复被修改的系统属性与内核参数
# - 卸载 bind mount 覆盖（logd/update_engine/OTA 目录/WiFi conf/蓝牙日志 tmpfs/数据回传 7 二进制）
# - 恢复 MGLRU 内核参数（lru_gen.enabled → 出厂值 0x0003；v2.3.9 起仅作升级兜底，见第 4 节）
# - 清理 config.json 数据目录与日志
# 说明：KernelSU 卸载模块时自动执行本脚本（存在即调用）
# ============================================================

WORK_DIR="/data/adb/logd_disabler"
CONFIG_DIR="/data/adb/coloros_optimize"
ORIG_STATE_FILE="$WORK_DIR/pkg_orig_state.txt"   # 【v2.3.19-fix】包归属基线表

ui_print "======================================"
ui_print "  ColorOS 优化 回滚中..."
ui_print "======================================"

log() { echo "$@" >> "$WORK_DIR/uninstall.log" 2>/dev/null; }
mkdir -p "$WORK_DIR" 2>/dev/null
log "========== uninstall.sh 开始 =========="
log "时间: $(date)"

# 静默执行 pm（与 service.sh 一致的 su 提升策略）
PMX_USE_SU=0
if command -v su >/dev/null 2>&1 && su -c "id" 2>&1 | grep -qE "uid=0|root"; then
    PMX_USE_SU=1
fi
pmx() {
    if [ "$PMX_USE_SU" = "1" ]; then su -c "$*" 2>/dev/null; else "$@" 2>/dev/null; fi
}

# ===================== 1. 恢复全部包 =====================
# 汇总 service.sh 中所有可能被禁用的包（PKG_TABLE + 特殊块 + 总开关）
ui_print "- 恢复被禁用的包..."
# 注意：下面是「超集清单」，允许包含 service.sh 已不再主动禁用的历史包。
#   ★ 两个"死包名"【不可删】，删了会让老用户永久被禁：
#     - com.android.wallpaper.livepicker —— fd4e530 从主题组移出，旧版曾禁用
#     - com.coloros.sceneservice         —— cfed859 前后两次移出，旧版曾禁用
#   这两个包在 service.sh / post-fs-data.sh / webroot 里 0 引用（已核），
#   只在本清单保留；升级过的设备上它们可能仍是禁用态，卸载时必须确保被启用。
# 注意：本清单是 shell 词分割列表，双引号内禁止出现 # 注释——否则会被当成包名。
ALL_PKGS="
com.oplus.healthservice
com.oplus.trafficmonitor
com.oplus.dmp
com.oplus.games
com.oplus.cosa
com.oplus.pay
com.coloros.securepay
com.oplus.wifibackuprestore
com.heytap.cloud
com.oplus.aimemory
com.oplus.aiunit
com.oplus.aiwidgets
com.oplus.aiwriter
com.oplus.metis
com.oplus.obrain
com.oplus.deepthinker
com.coloros.colordirectservice
com.oplus.ovoicemanager
com.oplus.ovoicemanager.wakeup
com.heytap.speechassist
com.oplus.ttsaccessibilityengine
com.oplus.themestore
com.heytap.themestore
com.oplus.keyguard.clock.magazine
com.oplus.keyguard.clock.gallery
com.oplus.keyguard.clock.graffiti
com.oplus.keyguard.personality.clocks
com.oplus.keyguard.style.widgets
  com.heytap.pictorial
  com.android.wallpaper.livepicker
  com.oplus.networksense
com.oplus.cellularqoe
com.oplus.tai.wifiqoe
com.oplus.tai.borderpresearch
com.oplus.nearcomm
com.oplus.securitykeyboard
com.coloros.securityguard
com.oplus.screenrecorder
com.coloros.karaoke
com.oplus.mediacontroller
com.oplus.mediaturbo
com.oplus.powermonitor
com.oplus.audiomonitor
com.oplus.logkit
com.oplus.engineermode
com.oplus.crashbox
com.oplus.contentportal
com.oplus.postmanservice
com.oplus.subsys
com.oplus.engineernetwork
com.coloros.ocs.opencapabilityservice
com.oplus.apprecover
com.oplus.notificationmanager
com.heytap.accessory
com.oplus.linker
com.oplus.remotecontrol
com.oplus.travelengine
com.oplus.nearcomm
com.oplus.mediaturbo
com.coloros.colordirectservice
com.oplus.deepthinker
com.oplus.engineernetwork
com.oplus.ota
com.oplus.sau
com.oplus.cota
com.oplus.romupdate
com.oplus.upgradeguide
  com.oplus.statistics.rom
  com.coloros.assistantscreen
  com.heytap.quicksearchbox
  com.coloros.sceneservice
  com.oplus.onetrace
  com.oplus.midas
  com.oplus.qualityprotect
com.heytap.htms
com.heytap.mcs
com.heytap.mydevices
com.oplus.pantanal.ums
com.oppo.ctautoregist
com.oplus.thirdkit
com.wifi.masterkey.lite
"
RESTORED=0
SKIPPED=0
for pkg in $ALL_PKGS; do
    # 【v2.3.19-fix】按归属基线回滚：只还原"本模块禁用过"的包（基线=enabled）。
    #   - 基线 disabled/missing（用户自己禁/卸的）→ 原样保留，绝不动
    #   - 绝不 install-existing：本模块从不卸载（P0 铁律），包不可见=用户卸的，无权复活
    #   - 无记录（旧版遗留包/首次启动前卸载）→ 兜底：仅当"可见且被禁用"才 enable（不安装）
    orig=""
    [ -f "$ORIG_STATE_FILE" ] && orig=$(grep -m1 "^$pkg|" "$ORIG_STATE_FILE" 2>/dev/null | cut -d'|' -f2)
    if [ "$orig" = "disabled" ] || [ "$orig" = "missing" ]; then
        SKIPPED=$((SKIPPED + 1))   # 用户既存状态，保留
        continue
    fi
    # -x 整行精确匹配（防前缀撞车误判）
    if pmx pm list packages -d --user 0 2>/dev/null | grep -qxF "package:$pkg"; then
        if pmx pm enable --user 0 "$pkg" >/dev/null 2>&1; then
            RESTORED=$((RESTORED + 1))
        fi
    else
        SKIPPED=$((SKIPPED + 1))   # 已启用 / 不存在 → 无需恢复
    fi
done
log "包恢复完成: 恢复 $RESTORED 个, 跳过 $SKIPPED 个"
ui_print "  已恢复 $RESTORED 个包"

# ===================== 2. 卸载 bind mount =====================
# 【v2.3.7】范围补全：原版只覆盖 /system/bin 的 logd/update_engine + OTA 目录，
#   漏了 /system/xbin，也完全没覆盖 v2.3.7 新增的 WiFi/蓝牙日志挂载。
#   漏 umount 的后果：卸载模块后挂载依然存在，配置看似"没恢复"。
ui_print "- 卸载挂载覆盖..."
for bin in logd logcat logpersist.start logpersist.stop logtagd update_engine update_engine_client; do
    umount "/system/bin/$bin" 2>/dev/null
    umount "/system/xbin/$bin" 2>/dev/null
done
# --- 【v2.3.8】数据回传与采集守护：卸载对 6 个二进制的 bind，恢复原始可执行文件 ---
#   /system/vendor 是指向 /vendor 的软链，rc 里的 /system/vendor/bin/xxx
#   实际解析到 /vendor/bin/xxx，故只需 umount /vendor 路径即可。
#   注：mediametrics 已于 v2.3.10 移出禁用清单（禁用会让 Oboe/AAudio 应用无声+ANR），
#       此处仍保留 umount 一行作为兜底 —— 若卸载的是仍会 bind 它的旧版本，一并还原。
for dc in /system_ext/bin/midasd /system_ext/bin/ostatsd /system_ext/bin/ostats_pullerd \
          /system_ext/bin/ostats_tpd /system_ext/bin/criticallog \
          /vendor/bin/subsystem_ramdump /system/bin/mediametrics; do
    umount "$dc" 2>/dev/null
done
for apk_dir in /system/app/OTA /system/priv-app/OTA /system/app/OplusOTA /system/priv-app/OplusOTA; do
    umount "$apk_dir" 2>/dev/null
done
# --- WiFi 日志：卸载对 /odm 源 conf 的 bind，恢复原始 LOG_PATH_FLAG = 1 ---
umount /odm/etc/wifi/cnss_diag.conf 2>/dev/null
umount /odm/etc/wifi/cnss_diag_always_on.conf 2>/dev/null
# --- WiFi 日志：卸载对 persist 副本的 bind（v2.3.7 新增，wifiserver 的 cp 目标）---
umount /mnt/vendor/persist/wlan/cnss_diag.conf 2>/dev/null
umount /mnt/vendor/persist/wlan/cnss_diag_always_on.conf 2>/dev/null
# --- WiFi 日志：卸载路径3 的 tmpfs 覆盖与 fallback 配置（纵深防御层）---
#   三个写入目录 umount 后露出底层真实空目录，写入恢复落盘行为。
umount /data/vendor/wifi/logs 2>/dev/null
umount /data/vendor/wifi/wlan_logs 2>/dev/null
umount /data/vendor/wifi/buffered_wlan_logs 2>/dev/null
umount /data/vendor/wifi/cnss_diag.conf 2>/dev/null
# --- 蓝牙日志：卸载 tmpfs overlay ---
#   tmpfs 内容随 umount 一并消失；磁盘上原有的 bluetooth_*.log 因此重新可见
#   （本模块从不删除它们，只是被遮蔽）。
umount /data/misc/bluetooth/logs 2>/dev/null
# --- 【新增】云控域名 hosts 覆盖：循环卸载本模块的挂载层 ---
#   只卸"带本模块标记段"的顶层；其它 hosts 模块（bindhosts 等）的层保持不动。
#   源文件 hosts.cloud 在卸载成功后删除；若被上层压住卸不掉，留给重启清理。
MODDIR=${0%/*}
[ -d "$MODDIR" ] || MODDIR="/data/adb/modules/Logd_Disabler_ColorOS16"
if [ -f "$MODDIR/cloud_hosts.sh" ]; then
    . "$MODDIR/cloud_hosts.sh"
    cloud_hosts_remove
fi
log "挂载卸载完成（含 WiFi conf / WiFi 写入目录 tmpfs / 蓝牙日志 tmpfs / 云控 hosts）"

# ===================== 3. 恢复系统属性 =====================
ui_print "- 恢复系统属性..."
# 【v2.3.20 审计】本段只保留「模块真的改过 + 有真实读取方」的属性。
# 已删（全机 0 读取方，模块也不再写，卸载无需"恢复"）：
#   logd.logpersistd.enable / persist.logd.disabled / logd.logpersistd
#   persist.ota.auto_download / persist.sys.recovery_update / persist.sys.ota.disabled
#   persist.sys.oplus.ad_enable / personalized_ad / ad.track / usage_stat_enable / oppo.collect
#   persist.sys.lockscreen_magazine
# 旧版本写进去的残留值都是惰性的（无读取方），卸载时不再折腾，避免"看起来恢复了"的假象。
# DevLock
# 【注意】只清历史遗留的空属性 persist.dev.option.lock（ColorOS 无读取方）。
#   不回写 development_settings_enabled —— 那是用户自己的开关选择，
#   卸载模块不应替用户改回来（旧版"锁定"语义已废弃，见 service.sh 第 3 节）。
setprop persist.dev.option.lock 0 2>/dev/null
# 预加载
# 【v2.3.20 审计】只保留 persist.sys.preload（唯一有真实读取方 /system_ext/bin/iopgp）。
#   以下 9 个属性全机零读取方（已扫全部 APK dex + 原生 bin/lib64 + init rc），
#   模块也不再写它们，卸载时自然无需"恢复"：
#   monitor / hotstart / assert.panic / debug.kept / profiler_ms /
#   strictmode.disable / strictmode.visual / traced.enable / traced_perf.enable
# 【原则】不写没有读取方的属性，避免制造"看起来恢复了"的假象。
setprop persist.sys.preload 1 2>/dev/null
# 重启 logd（若有）
start logd 2>/dev/null
start update_engine 2>/dev/null
# --- 【v2.3.8】重启 class main 采集服务（bind 已在第 2 节 umount）---
start criticallog 2>/dev/null
# mediametrics 自 v2.3.10 起不在禁用清单内，此处 start 仅作兜底（服务本就在跑时无副作用）
start mediametrics 2>/dev/null
# midasd/ostats* 是 disabled + on property:sys.boot_completed=1 属性触发，
# 属性值未被本模块修改（B 方案不碰 persist.*），下次开机或属性变化时自动恢复。

# ===================== 4. 恢复内核参数 =====================
ui_print "- 恢复内核参数..."
# 【v2.3.20 审计】只回写模块真正改过、且"关闭值"已验证为出厂的项。
# 删掉的三类（原样写回反而会破坏出厂状态）：
#   ① binder debug_mask 255：内核默认 0，写 255 = 打开全部 Binder 调试
#   ② dirty_background_ratio 10：本机 init.rc:1896 出厂 5
#   ③ printk_console_loglevel：本机无此 sysctl（写入静默失败）
#      khugepaged/defrag：0/1 整数文件，写 always 报 EINVAL
# 【v2.3.21】service.sh 已停写 swappiness / printk / compact_unevictable_allowed /
#   dirty_ratio / THP-defrag（详见 service.sh 第 7/8 节审计注释）。但卸载发生在
#   "不重启"的时刻，从旧版本升级上来的机器可能仍留着旧版写入的值 → 本段保留回滚。
#   写的都是实测出厂值（THP 两项写厂商终值 never，不是内核默认的 madvise），
#   幂等；对新装用户等于把出厂值再写一遍，无副作用。
# 【金标准】卸载后重启，内核与厂商 post_boot 脚本会自行恢复，本段只是免去"必须重启"。
echo 1 > /proc/sys/kernel/sched_schedstats 2>/dev/null
echo 100 > /proc/sys/vm/vfs_cache_pressure 2>/dev/null
# THP（enabled + defrag）：【出厂终值是 never】，不是内核默认的 madvise ——
#   厂商 /vendor/bin/init.kernel.post_boot.sh:261/263 自己写 never，且该脚本在模块
#   之后执行（实测：模块写 madvise，重启后终值仍是 never）。
#   ⚠️ 卸载要还原的是"出厂终值"：写 madvise 会让 ON 用户（THP 已是 never）卸载后
#   不重启的窗口里 THP 被错误打开 —— 这正是 v2.3.21 修掉的回滚 bug。
#   【v2.3.22】模块已彻底不写 THP（该开关删除），以下两行只服务旧版（≤v2.3.21）
#   残留：旧版"关"分支写过 madvise，卸载时拉回 never。写 never 幂等、零副作用。
echo never > /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null
echo never > /sys/kernel/mm/transparent_hugepage/defrag 2>/dev/null
# --- 以下 3 项为 v2.3.21 删除的写入，仅作旧版升级残留的回滚 ---
echo 100 > /proc/sys/vm/swappiness 2>/dev/null
echo 1 > /proc/sys/vm/compact_unevictable_allowed 2>/dev/null
echo 20 > /proc/sys/vm/dirty_ratio 2>/dev/null
# printk：真实终值由 /vendor/bin/init.qcom.sh:455-465 按 build.type 决定
#   （userdebug/eng → "6 6 1 7"；user → "4 3 1 4"）。这里镜像同一判定。
#   【纠正 v2.3.21】旧版写死 "4 6 1 7" 是 init.qti.kernel.rc:44 的【早期值】，
#   随后会被 init.qcom.sh 覆盖，并不是系统终值（实测本机 ro.build.type=user，
#   终值 = "4 3 1 4"）→ 写死它等于把 default_message_loglevel 从 3 抬到 6。
case "$(getprop ro.build.type)" in
    userdebug|eng) echo "6 6 1 7" > /proc/sys/kernel/printk 2>/dev/null ;;
    *)             echo "4 3 1 4" > /proc/sys/kernel/printk 2>/dev/null ;;
esac
# --- 【v2.3.9】MGLRU：写回出厂值 0x0003（本模块已移除 MGLRU 开关，此行为升级兜底）---
# 【背景】实测 /proc/config.gz: CONFIG_LRU_GEN=y + CONFIG_LRU_GEN_ENABLED=y
#   → 该内核出厂 MGLRU 即为【开启】(0x0003)，post-fs-data.sh 基线日志也实测 =0x0003。
# 【v2.3.8 的 bug】此处原本写 0x0000 并注释为「出厂值」——是错的，等于卸载时把出厂
#   开着的特性关掉 = 反向降级，故已修正；v2.3.9 起 service.sh 完全不再写 lru_gen。
# 【为什么保留这一行】从 v2.3.8 升级的用户，若当时开关处于「关闭」状态，lru_gen 已被写成
#   0x0000（比出厂更激进），本行把它拉回出厂 0x0003。对从未受影响的机器，0x0003 = 出厂值，
#   写入是幂等的 no-op，无副作用。
# 【警告】仅写 sysfs，非法值内核返回 EINVAL 拒绝，不会 panic、不涉及 init/zygote。
echo 0x0003 > /sys/kernel/mm/lru_gen/enabled 2>/dev/null
log "[MGLRU] 卸载回滚：lru_gen.enabled=$(cat /sys/kernel/mm/lru_gen/enabled 2>/dev/null) (出厂值 0x0003)"

# ===================== 4b. 去温控回滚（⚠️ 必须在第 5 节清理 WORK_DIR 之前） =====================
# 【范围】与 service.sh 8c / post-fs-data.sh 完全同源的白名单：仅 CPU/GPU/表面温感 zone
#        与限频/降亮阀门；安全 zone（bcl/ibat/usb/PMIC/充电/Modem/相机）从未被本模块改动。
# 【动作】zone → enabled；阀门 → 按开机快照逐点回写；oiface 属性 → 按原值文件回写。
ui_print "- 恢复温控（zone/阀门/oiface 属性）..."
_tzc=0
for z in /sys/class/thermal/thermal_zone*; do
    _t=$(cat "$z/type" 2>/dev/null) || continue
    case "$_t" in
        cpu-*|cpuss-*|gpuss-*|shell_front|shell_frame|shell_back|skin-msm-therm)
            if echo enabled > "$z/mode" 2>/dev/null; then _tzc=$((_tzc+1)); fi ;;
    esac
done
_zc=0
SNAP="$WORK_DIR/thermal_cooling_snapshot.txt"
if [ -f "$SNAP" ]; then
    while IFS='=' read -r _i _v; do
        [ -n "$_i" ] || continue
        if echo "$_v" > "/sys/class/thermal/cooling_device$_i/cur_state" 2>/dev/null; then
            _zc=$((_zc+1))
        fi
    done < "$SNAP"
fi
OIFACE_ORIG="$WORK_DIR/oiface_orig.txt"
if [ -s "$OIFACE_ORIG" ]; then
    setprop persist.sys.oiface.enable "$(cat "$OIFACE_ORIG" 2>/dev/null)"
fi
# 档③：Oplus 档位表（/odm/etc/temperature_profile/sys_thermal_control_config.xml）
#   由 post-fs-data.sh 用 bind 挂 $WORK_DIR/thermal_neutral.xml 覆盖。必须先 umount 还原，
#   否则第 5 节清掉中和表后，bind 仍指向已删除文件（内核保留 inode，但内容成孤儿）。
_ttx=0
_TZC_XML="/odm/etc/temperature_profile/sys_thermal_control_config.xml"
if grep -qF " $_TZC_XML " /proc/mounts 2>/dev/null; then
    if umount "$_TZC_XML" 2>/dev/null; then _ttx=1; fi
fi
log "[Thermal] 卸载回滚: zone=$_tzc 回写 enabled / cooling=$_zc 按快照还原 / oiface=$(getprop persist.sys.oiface.enable 2>/dev/null) / 档③ 档位表 umount=$_ttx"
rm -f "$SNAP" "$OIFACE_ORIG" 2>/dev/null

# ===================== 5. 清理配置与日志 =====================
ui_print "- 清理配置数据..."
rm -rf "$CONFIG_DIR" 2>/dev/null
rm -f "$WORK_DIR/dummy" 2>/dev/null
# v2.3.36：档③ 去温控的中和表副本（umount 已在 4b 完成，这里只删文件）
rm -f "$WORK_DIR/thermal_neutral.xml" "$WORK_DIR/thermal_neutral.xml.tmp" 2>/dev/null
rm -f "$WORK_DIR/thermal_bind_at" 2>/dev/null
# v2.3.38：软重启重放保护的状态（boot_id 记录 + 并发锁目录）
rm -f "$WORK_DIR/.last_boot_id" 2>/dev/null
rm -rf "$WORK_DIR/.post-fs-data.lock" 2>/dev/null
rm -f "$ORIG_STATE_FILE" 2>/dev/null   # 清理包归属基线（回滚已完成，无残留）
# v2.3.7：清理 WiFi persist 副本临时文件
rm -f "$WORK_DIR/cnss_diag.persist.conf" 2>/dev/null
rm -f "$WORK_DIR/cnss_diag_always_on.persist.conf" 2>/dev/null
# 【警告】fallback 配置仅在【本模块创建】时删除（靠 marker 判定），
#   系统原本就有该文件的情况一律保留，绝不误删。
if [ -f "$WORK_DIR/.wifi_fb_conf_created" ]; then
    rm -f /data/vendor/wifi/cnss_diag.conf 2>/dev/null
    rm -f "$WORK_DIR/.wifi_fb_conf_created" 2>/dev/null
fi
# 【警告】回收写入目录（umount 已在第 2 节完成）。用 rmdir 而非 rm -rf：
#   非空说明系统正在使用，一律保留不删。
if [ -f "$WORK_DIR/.wifi_dirs_created" ]; then
    # v2.3.7+：marker 精确记录本模块新建的目录
    while IFS= read -r _d; do
        [ -n "$_d" ] && rmdir "$_d" 2>/dev/null
    done < "$WORK_DIR/.wifi_dirs_created"
    rm -f "$WORK_DIR/.wifi_dirs_created" 2>/dev/null
else
    # 【兼容 ≤v2.3.6】那两个目录由旧版创建，当时还没有 marker 机制。
    # 只回退这两个【实测确认模块新建】的路径；/data/vendor/wifi/logs 是系统原生目录，
    # 任何情况下都不碰。仍只用 rmdir（空才删），非空即保留。
    rmdir /data/vendor/wifi/wlan_logs 2>/dev/null
    rmdir /data/vendor/wifi/buffered_wlan_logs 2>/dev/null
fi
# 清理 bootloop 保护文件
rm -f /data/adb/coloros_optimize_boot_count /data/adb/coloros16_boot_count 2>/dev/null
rm -f /data/adb/coloros_optimize_bootloop_flag /data/adb/coloros16_bootloop_flag 2>/dev/null
log "已删除配置目录: $CONFIG_DIR"
# 清理 WORK_DIR 日志与临时文件
rm -f "$WORK_DIR/service.log" 2>/dev/null
rm -f "$WORK_DIR/service_status.log" 2>/dev/null
rm -f "$WORK_DIR/post-fs-data.log" 2>/dev/null
rm -f "$WORK_DIR/uninstall.log" 2>/dev/null
rm -f "$WORK_DIR/debug_info.txt" 2>/dev/null
log "已清理 WORK_DIR 日志文件"
log "========== uninstall.sh 完成 =========="

ui_print "✅ 回滚完成！所有被禁用的包、属性、内核参数已恢复。"
ui_print "   建议重启一次设备以彻底恢复系统服务（logd/update_engine）。"
