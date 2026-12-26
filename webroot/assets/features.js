// ===================== 功能定义（从 index.html 拆出，供 CI 单测直接读取） =====================
// 加载顺序：index.html 中本文件必须先于主 <script> 引入（经典脚本，FEATURES 挂为全局）。
// ===================== 功能定义 =====================
var FEATURES = [
{ group: '系统控制与日志', groupIcon: 'security--outlined', items: [
  { key: 'bootfix_masterkey', icon: 'healing--outlined', title: '开机崩溃修复',
    desc: '禁用会拖崩开机流程的第三方同步服务（默认开）',
    defaultOn: true,
    detail: '原理：PMS 就绪后立即 pm disable-user 掉第三方同步应用 com.wifi.masterkey.lite（WiFi 万能钥匙极速版）。\n\n启动链（实测 2026-10-02）：系统在账户变为不可同步时走 SyncManager.sendOnUnsyncableAccount()，向该账户的 SyncAdapter 服务 bindService；命中这个包的 AccountSyncV5Service 时抛 SecurityException: Not allowed to bind to service，system_server 随即崩溃。当天 9 条 system_server_crash 全是同一堆栈，单次开机 69s/87s/104s 连崩 3 次，卡在开机动画。\n\n效果：包被禁用后它的 SyncAdapter 不再进入枚举，bind 不再发生，开机恢复正常；禁用状态写入 package-restrictions.xml，一次成功长期有效。\n\n代价：该 App 不可用。本机 PKG110 实测未安装该包（pm list 全表无此项）→ 当前是空操作。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'p=com.wifi.masterkey.lite; if ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo notinstalled; elif pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo disabled; else echo enabled; fi',
    verifyCmd: 'echo "== 开关（config 无此键 = 默认开）=="; grep -oE "\"bootfix_masterkey\"[^,}]*" /data/adb/coloros_optimize/config.json 2>/dev/null || echo "(键不存在 → 默认开)"; echo "== 包状态 =="; for p in com.wifi.masterkey.lite; do if ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing（本机未装，本项不产生任何动作）"; elif pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; else echo "$p:enabled"; fi; done'
  },
  { key: 'disable_logd', icon: 'article--outlined', title: '系统日志',
    desc: '停止记录日志',
    detail: '原理：post-fs-data 阶段用空文件 bind 覆盖 /system/bin/logd、logcat、logpersist.start、logpersist.stop、logtagd（以及 /system/xbin 下同名文件）；late_start 再 stop logd、setprop ctl.stop logd，并按精确进程名 pkill 掉 logd / logpersistd / logcat / logtagd。\n\n启动链：init 按 /system/etc/init/logd.rc 以 class core 拉起 logd；logcat 与 logpersist 系列是同一套工具链入口。二进制被空文件占位后它们 exec 到空文件，起不来。\n\n效果：日志缓冲与落盘全断（实测禁用后 logcat -d 返回 0 行）。\n\n代价：出问题没有系统日志可查，排障要靠 dumpsys activity exit-info、/data/system/dropbox、/proc 取时间戳。第三方 App 若强依赖 logd socket，行为未实测。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'd=$(stat -c %s /data/adb/logd_disabler/dummy 2>/dev/null); s=$(stat -c %s /system/bin/logd 2>/dev/null); if [ -n "$d" ] && [ -n "$s" ] && [ "$s" = "$d" ]; then echo disabled; else echo enabled; fi',
    verifyCmd: 'echo "== A. 二进制覆盖（判据 = 尺寸 == 【实际 dummy 尺寸】；切勿用挂载条数，装 metamodule 被 tmpfs 遮蔽时会假绿）=="; d=$(stat -c %s /data/adb/logd_disabler/dummy 2>/dev/null); echo "  dummy=${d:-读不到} 字节"; for b in /system/bin/logd /system/bin/logcat /system/bin/logpersist.start /system/bin/logpersist.stop /system/bin/logtagd; do if [ ! -e "$b" ]; then echo "  [无此文件] $b（本机型不存在，属正常；COS17 实测只剩 logd 与 logcat）"; else s=$(stat -c %s "$b" 2>/dev/null); if [ -n "$d" ] && [ "$s" = "$d" ]; then echo "  [生效]   $b size=$s"; else echo "  [未生效] $b size=${s:-读不到}"; fi; fi; done; echo "== B. 进程（init.svc 为权威，pgrep 仅辅助）=="; echo "  init.svc.logd=[$(getprop init.svc.logd)] (期望 stopped 或空)"; echo "  init.svc_debug_pid.logd=[$(getprop init.svc_debug_pid.logd)]"; echo "  pgrep -x logd=[$(pgrep -x logd 2>/dev/null)] (为空不代表已停：comm 被改写时查不到，以 init.svc 为准)"'
  },
  { key: 'block_ota', icon: 'system_update_alt--outlined', title: '系统更新',
    desc: '禁止自动更新',
    detail: '原理：禁用 ota / sau / cota / romupdate / upgradeguide 5 个包；bind 空文件覆盖 /system/bin/update_engine 与 update_engine_client、OTA 应用目录；清掉 ota 缓存目录；再 stop + pkill update_engine。\n\n启动链：更新动作由 update_engine（init 服务，AOSP 更新引擎）执行；com.oplus.ota 提供 OTAProvider / OTAExportUiProvider 与 EnterpriseOTAService；romupdate 的 UpdateReceiver、UpdatePushService 接推送；cota 的 AlarmReceiver、BootReceiver 定时与开机检查；upgradeguide 的 CardDataProvider 供桌面升级卡片；sau 管静默自动更新开关。\n\n效果：检查、下载、推送、安装四条链全断，OTA 目录被空文件占位，安装包无处落地。\n\n代价：需要手动升级系统时必须先关本项并重启一次；系统更新入口打不开。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    pkgs: ['com.oplus.ota', 'com.oplus.sau', 'com.oplus.cota', 'com.oplus.romupdate', 'com.oplus.upgradeguide'],
    checkCmd: 'pgrep -x update_engine >/dev/null 2>&1 && echo running || echo stopped',
    verifyCmd: 'echo "进程:"; pgrep -x update_engine >/dev/null 2>&1 && echo running || echo stopped; echo "包:"; for p in com.oplus.ota com.oplus.sau com.oplus.cota com.oplus.romupdate com.oplus.upgradeguide; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done'
  },
  { key: 'lock_developer_options', icon: 'admin_panel_settings--outlined', title: '开发者选项',
    desc: '开机保持开发者选项开启（防被系统重置关闭）',
    detail: '原理：每次开机把 Settings.Global 的 development_settings_enabled 写回 1（boot-completed 与 service 两处）。\n\n启动链：该键由 system_server 的 SettingsProvider 持有，设置页与 adb 相关开关读它；模块只写设置数据库，不改系统分区。\n\n效果：被系统或 OTA 重置成 0 之后，下次开机会被拉回 1，开发者选项不会自己消失。\n\n代价：无。本项只在开启时写 1；关闭后模块完全不碰这个键，你手动关开发者选项也不会被改回来。旧版曾反向写 0 并设 persist.dev.option.lock（实测无读取方），该问题已修。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'test "$(settings get global development_settings_enabled 2>/dev/null)" = "1" && echo on || echo off',
    verifyCmd: 'echo "dev=$(settings get global development_settings_enabled 2>/dev/null)"; echo "lock=$(getprop persist.dev.option.lock 2>/dev/null)（历史遗留属性，ColorOS16 无读取方，仅作残留检查）"; echo "adb=$(settings get global adb_enabled 2>/dev/null)"'
  },
  { key: 'kill_redundant_processes', icon: 'memory--outlined', title: '后台进程',
    desc: '清理无用进程',
    detail: '原理：按进程名精确查杀 6 个名字：smartscene、preload、sysmonitor、hotstart、daemondaemon、oplusmemchecker（pkill -9 -x，不用 -f，不会误伤子串同名进程）。\n\n启动链（实测 2026-11）：遍历 /proc/*/comm 并在 /system、/system_ext、/vendor、/odm、/product 全盘 find，对 6 个名字均 0 命中；场景服务的真身是 com.coloros.sceneservice（实测 pid 18774 照常运行，进程名不同）。\n\n效果：本机没有任何对象可杀，实际为空操作。\n\n代价：无（真机上不产生行为）。若某机型确实存在同名进程，杀掉后 init 会重新拉起，只影响当次开机；本项不写任何属性。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'r="ok"; pgrep -x smartscene >/dev/null 2>&1 && r="running"; pgrep -x sysmonitor >/dev/null 2>&1 && r="running"; pgrep -x hotstart >/dev/null 2>&1 && r="running"; echo "$r"',
    verifyCmd: 'echo "smartscene:"; pgrep -x smartscene 2>/dev/null || echo stopped; echo "preload:"; pgrep -x preload 2>/dev/null || echo stopped; echo "sysmonitor:"; pgrep -x sysmonitor 2>/dev/null || echo stopped; echo "hotstart:"; pgrep -x hotstart 2>/dev/null || echo stopped'
  },
  { key: 'system_prop_toggles', icon: 'tune--outlined', title: '预加载',
    desc: '关闭预加载，应用改为用到时才加载',
    detail: '原理：只写一个属性 persist.sys.preload=0（关闭时写回出厂值 1）。\n\n启动链（实测扫描）：全部 APK 的 dex、四个分区的 bin 与 lib64、全部 init rc 中，persist.sys.preload 的命中只有 /system_ext/bin/iopgp，且命中的字符串是 persist.sys.preload.dump（另一个属性）；没有找到读 persist.sys.preload 本体的组件。\n\n效果：写入成功，但读取方未找到 → 高度疑似空操作（冷启动耗时差异未实测）。\n\n代价：无。原先一并写的 9 个属性（monitor、hotstart、assert.panic、strictmode 系、traced 系）实测零读取方，已删除。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'test "$(getprop persist.sys.preload)" = "0" && echo set || echo unset',
    verifyCmd: 'echo "preload=$(getprop persist.sys.preload 2>/dev/null)"'
  },
  { key: 'disable_wifi_log', icon: 'wifi--outlined', title: 'WiFi日志',
    desc: '日志只留内存，不写入磁盘',
    detail: '原理：把 /odm/etc/wifi/cnss_diag.conf、cnss_diag_always_on.conf 与 /mnt/vendor/persist/wlan/ 下同名副本共 4 处 bind 成 LOG_PATH_FLAG=0；再把 /data/vendor/wifi/logs、wlan_logs、buffered_wlan_logs 三个目录挂成 tmpfs。\n\n启动链（实测）：wifiserver（init 服务，oneshot，开机 +10s）把 /odm 的 conf cp 到 persist；cnss_diag 由 persist.sys.oplus.wifi.qms_setting=1 或 sys.oplus.wifi.connect.firmware_log=1 触发，读 conf 决定写不写日志。KSU 的 post-fs-data 在 +71s 才执行，所以 /odm 源与 persist 副本两条路径都要盖。\n\n效果：驱动写日志会成功、不报错，但完全不落盘，重启自动清空。\n\n代价：WiFi 出问题时缺少驱动日志，排障少一层证据。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'a=$(grep -E "^LOG_PATH_FLAG" /odm/etc/wifi/cnss_diag.conf 2>/dev/null | tr -d "\r" | grep -oE "[0-9]+$"); b=$(grep -E "^LOG_PATH_FLAG" /odm/etc/wifi/cnss_diag_always_on.conf 2>/dev/null | tr -d "\r" | grep -oE "[0-9]+$"); c=$(grep -E "^LOG_PATH_FLAG" /mnt/vendor/persist/wlan/cnss_diag.conf 2>/dev/null | tr -d "\r" | grep -oE "[0-9]+$"); d=$(grep -E "^LOG_PATH_FLAG" /mnt/vendor/persist/wlan/cnss_diag_always_on.conf 2>/dev/null | tr -d "\r" | grep -oE "[0-9]+$"); t=$(grep -cE " /data/vendor/wifi/(logs|wlan_logs|buffered_wlan_logs) " /proc/mounts 2>/dev/null || true); if [ "${a:-x}" = "0" ] && [ "${b:-x}" = "0" ] && [ "${c:-x}" = "0" ] && [ "${d:-x}" = "0" ] && [ "${t:-0}" = "3" ]; then echo disabled; else echo enabled; fi',
    verifyCmd: 'echo "== A. 启动状态（期望 空或 stopped，绝不能是 running）=="; echo "wifidriverlog_on        = [$(getprop init.svc.wifidriverlog_on)]"; echo "wifidriverlog_always_on = [$(getprop init.svc.wifidriverlog_always_on)]  (空=从未被 start/stop 引用过，不代表未注册)"; echo "cnss_diag_pid 属性      = [$(getprop vendor.oplus.wifi.cnss_diag_pid)] (空=本次开机从未运行)"; echo "== B. 触发条件（任一满足即拉起 cnss_diag）=="; echo "qms_setting     = $(getprop persist.sys.oplus.wifi.qms_setting)  (=1 直接启动)"; echo "assert.panic    = $(getprop persist.sys.assert.panic)  (rc 要求字面 true，0/1 均不触发)"; echo "debuglog.config = $(getprop persist.sys.debuglog.config)"; echo "firmware_log    = [$(getprop sys.oplus.wifi.connect.firmware_log)]  (=1 启动 always_on)"; echo "== C. 挂载（期望 4 条 = /odm 2 + persist 2）=="; grep cnss_diag /proc/mounts 2>/dev/null | sed "s/ f2fs.*//" | sed "s/ ext4.*//" || echo "(无挂载)"; echo "== D. 路径1 /odm 源（期望 = 0）=="; grep -H "^LOG_PATH_FLAG" /odm/etc/wifi/cnss_diag.conf /odm/etc/wifi/cnss_diag_always_on.conf 2>/dev/null | tr -d "\r"; echo "== E. 路径2 persist 副本（cnss_diag -m 实际读取 ← 决定性证据，期望 = 0）=="; grep -H "^LOG_PATH_FLAG" /mnt/vendor/persist/wlan/cnss_diag.conf /mnt/vendor/persist/wlan/cnss_diag_always_on.conf 2>/dev/null | tr -d "\r"; echo "== persist 副本 mtime（应晚于本模块 post-fs-data 执行时刻）=="; stat -c "%y %n" /mnt/vendor/persist/wlan/cnss_diag.conf 2>/dev/null; echo "== F. 路径3 fallback 配置（期望 = 0 或 未创建）=="; if [ -f /data/vendor/wifi/cnss_diag.conf ]; then grep -H "^LOG_PATH_FLAG" /data/vendor/wifi/cnss_diag.conf 2>/dev/null | tr -d "\r"; else echo "未创建（系统本无此文件）"; fi; echo "== G. 写入目录 tmpfs 化（期望 1/1/1 = 写入只进内存，重启清零）=="; for d in logs wlan_logs buffered_wlan_logs; do c=$(grep -c " /data/vendor/wifi/$d " /proc/mounts 2>/dev/null || true); echo "  $d: tmpfs=$c"; done; echo "  当前占用:"; du -sh /data/vendor/wifi/logs /data/vendor/wifi/wlan_logs /data/vendor/wifi/buffered_wlan_logs 2>/dev/null; echo "  (未列出者 = 不存在)"; echo "== H. SELinux 上下文（odm=vendor_configs_file / persist=mnt_vendor_file / wifi 目录按 file_contexts）=="; ls -Z /odm/etc/wifi/cnss_diag.conf /mnt/vendor/persist/wlan/cnss_diag.conf 2>/dev/null; ls -Zd /data/vendor/wifi/logs /data/vendor/wifi/wlan_logs /data/vendor/wifi/buffered_wlan_logs 2>/dev/null; echo "== I. 写入者进程 =="; pid=$(pidof cnss_diag 2>/dev/null); echo "cnss_diag: ${pid:-未运行}"; echo "== J. 属性观测(不改) =="; echo "fulldump=$(getprop persist.sys.oplus.wifi.fulldump.enable 2>/dev/null)"; echo "minidump=$(getprop ro.oplus.wifi.minidump.enable.state 2>/dev/null)"'
  },
  { key: 'disable_bluetooth_log', icon: 'bluetooth--outlined', title: '蓝牙日志',
    desc: '日志只留内存，不写入磁盘',
    detail: '原理：把 /data/misc/bluetooth/logs 挂成 128MB tmpfs（uid/gid 1002、mode 770），并 chcon 成 bluetooth_logs_data_file。\n\n启动链：蓝牙栈（com.android.bluetooth 与 bluetooth 域进程）往该目录写 btsnoop 等日志；目录由 init 创建，模块在其后覆盖，写入路径不变。\n\n效果：日志只进内存，重启清零；磁盘上的旧日志重新可见。\n\n代价：蓝牙出问题缺少驱动日志。实测原日志约 50MB / 3 个文件，以约 16MB 每小时增长。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'if grep -q " /data/misc/bluetooth/logs " /proc/mounts 2>/dev/null; then echo tmpfs_mounted; else echo disk; fi',
    verifyCmd: 'echo "== 挂载（期望 1 条 tmpfs）=="; grep "bluetooth/logs" /proc/mounts 2>/dev/null || echo "(未 overlay)"; echo "== 目录上下文（期望 bluetooth_logs_data_file）=="; ls -Zd /data/misc/bluetooth/logs 2>/dev/null; echo "== 属主权限（期望 770 1002:1002）=="; stat -c "%a %u:%g" /data/misc/bluetooth/logs 2>/dev/null; echo "== 当前内容（应是本次开机在 tmpfs 内新建；磁盘旧日志已被遮蔽）=="; ls -la /data/misc/bluetooth/logs 2>/dev/null | tail -n +2; echo "== tmpfs 内占用（不落盘，重启清零）=="; du -sh /data/misc/bluetooth/logs 2>/dev/null; echo "== 写入进程 =="; pid=$(pidof com.android.bluetooth 2>/dev/null); echo "com.android.bluetooth: ${pid:-stopped}"'
  },
  { key: 'disable_data_collection', icon: 'cloud_off--outlined', title: '数据回传',
    desc: '屏蔽 6 个采集进程，停止实验室数据与关键日志上报',
    detail: '原理：bind 空文件覆盖 6 个二进制（midasd、ostatsd、ostats_pullerd、ostats_tpd、criticallog、subsystem_ramdump）；late_start 再按 pid 精确 kill 掉 bind 之前已启动的残留。\n\n启动链（实测 rc）：前 4 个属「实验室模式」采集链，rc 里是 disabled，靠 sys.boot_completed=1 且 persist.sys.*.enable=1 拉起；criticallog 属 class main；subsystem_ramdump 的真实服务名是 vendor.ss_ramdump。6 个都不是 critical，exec 失败只退避重试，不会触发重启。\n\n效果：这 6 条采集与转储链断掉，杀掉后不再回来。\n\n代价：系统出问题时少了 midas/ostats/criticallog/ramdump 证据。mediametrics 已从清单移除——它会让走 Oboe/AAudio 的应用建流阻塞、无声并 ANR（证据 /data/anr/anr_29538_2026-09-27-02-26-14-440）。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'n=0; d=$(stat -c %s /data/adb/logd_disabler/dummy 2>/dev/null); for b in /system_ext/bin/midasd /system_ext/bin/ostatsd /system_ext/bin/ostats_pullerd /system_ext/bin/ostats_tpd /system_ext/bin/criticallog /vendor/bin/subsystem_ramdump; do s=$(stat -c %s $b 2>/dev/null); [ -n "$d" ] && [ "$s" = "$d" ] && n=$((n+1)); done; if [ "$n" = "6" ]; then echo disabled; else echo enabled; fi',
    verifyCmd: 'echo "== A. bind 覆盖（生效判据 = 尺寸等于【实际 dummy 尺寸】；挂载条数只作参考：装了 metamodule 时 /system/bin tmpfs 会遮蔽 bind，条数仍为 6 但实际未生效）=="; d=$(stat -c %s /data/adb/logd_disabler/dummy 2>/dev/null); for b in /system_ext/bin/midasd /system_ext/bin/ostatsd /system_ext/bin/ostats_pullerd /system_ext/bin/ostats_tpd /system_ext/bin/criticallog /vendor/bin/subsystem_ramdump; do s=$(stat -c %s $b 2>/dev/null); m=$(grep -c " $b " /proc/mounts 2>/dev/null); if [ -n "$d" ] && [ "$s" = "$d" ]; then echo "  [生效]   $b  size=$s (dummy=$d) 挂载=$m"; else echo "  [未生效] $b  size=${s:-缺} (dummy=${d:-读不到}) 挂载=$m"; fi; done; echo "  实测原始尺寸（仅供对照，随版本/机型变）: COS16 midasd=2029056 criticallog=81728 / COS17 midasd=2474968"; echo "== A2. mediametrics 必须【未】被覆盖（v2.3.10 关键回归项）=="; echo "  挂载=$(grep -c " /system/bin/mediametrics " /proc/mounts 2>/dev/null) (期望 0) size=$(stat -c %s /system/bin/mediametrics 2>/dev/null) (判据 = 不等于 dummy 尺寸 ${d:-?}；实测原值 COS16=18568 / COS17=18648) init.svc=[$(getprop init.svc.mediametrics 2>/dev/null)] (空或 running 均正常：COS16 实测 running / COS17 实测空，该服务未启动属系统行为；唯一判据 = 未被 bind)"; echo "== B. init.svc 状态（期望 stopped 或空，绝不能 running）=="; for s in midasd ostatsd ostats_pullerd ostats_tpd criticallog vendor.ss_ramdump; do echo "  $s = [$(getprop init.svc.$s 2>/dev/null)]"; done; echo "== C. 残留进程（期望空）=="; pidof midasd ostatsd ostats_pullerd ostats_tpd criticallog subsystem_ramdump 2>/dev/null || echo "  (无残留)"; echo "== D. 官方属性开关（rc 原生机制，B 方案【不】修改它们，仅作观测）=="; echo "  midasd.enable=$(getprop persist.sys.midasd.enable 2>/dev/null) ostatsd.enable=$(getprop persist.sys.ostatsd.enable 2>/dev/null) pullerd.enable=$(getprop persist.sys.ostats_pullerd.enable 2>/dev/null) tpd.enable=$(getprop persist.sys.ostats_tpd.enable 2>/dev/null)"; echo "== E. critical 安全确认（本组服务不应出现在此清单）=="; grep -rn -w critical /system_ext/etc/init/*.rc 2>/dev/null | grep -v "###" | head -5 || echo "  ✅ /system_ext/etc/init 无 critical 标记"'
  }
  ]},
{ group: '隐私与广告', groupIcon: 'visibility_off--outlined', items: [
  { key: 'block_ads_and_tracking', icon: 'block--outlined', title: '广告与数据收集',
    desc: '关闭个性化广告画像与使用统计（OneTrace、体验计划等 4 包）',
      pkgs: ['com.oplus.statistics.rom', 'com.oplus.onetrace', 'com.oplus.midas', 'com.oplus.qualityprotect'],
      subNames: ['用户体验计划', 'OneTrace 追踪服务', 'Midas 统计进程（本机无此包）', '质量保护服务'],
      subDescs: [
        'ColorOS 用户体验计划统计主程序（statistics.rom），负责采集使用行为、生成统计报表并定时上报。',
        'ColorOS 全局行为追踪组件（onetrace），在应用前后台切换等节点记录事件，供广告画像与统计分析使用。',
        '本机实测未安装该包（pm list 全表无此项）；com.oplus.midas 只是共享进程名，真正的埋点落在 O Brain（obrain）的 MIDASService 与 nearx TrackEventProvider。',
        '质量保护服务（qualityprotect），后台稳定性检测组件，含 ThirdExceptionReportReceiver（三方异常上报）；它并不是统计进程的宿主（本机 com.oplus.midas 未安装）。'
      ],
      subDetails: [
        '原理：禁用统计主程序后，用户体验计划的定时采样与报表上报停止，系统不再收集使用行为数据。\n\n代价：ColorOS 产品改进计划失去数据来源；个性化广告因缺少画像退化为通用广告。',
        '原理：禁用后 onetrace 事件追踪与写入停止，广告画像与统计分析失去该数据源。\n\n代价：仅影响后台追踪上报；应用功能与通知不受影响。',
        '原理：本机没有这个包，禁用命令会跳过（日志记「不存在或已禁用」）。\n\n代价：无；要停 Midas 埋点得靠「AI 智能助手」项禁 obrain。',
        '原理：禁用后质量保护的后台检测与三方异常上报停止。\n\n代价：厂商侧收不到该类异常；对使用无感。'
      ],
      detail: '原理：禁用 statistics.rom、onetrace、com.oplus.midas、qualityprotect 4 个包。\n\n启动链（实测）：com.oplus.midas 在本机并未安装（pm list 全表无此项），它只是共享进程名；真正的埋点落地在 com.oplus.obrain 的 MIDASService、MIDASBootCompletedRecevier 与 nearx TrackEventProvider（本项不禁 obrain）。onetrace、statistics.rom、qualityprotect 都装在本机，禁用后其 provider / receiver 不再注册。\n\n效果：用户体验计划与 onetrace 埋点停止；Midas 那一项是空操作。\n\n代价：ColorOS 侧使用统计断供；个性化广告少一路画像数据，但仍会显示通用广告。注意 obrain 的埋点不在本项范围，要停它得用「AI 智能助手」项。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
      checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.statistics.rom" && echo disabled || echo enabled',
      verifyCmd: 'echo "包:"; for p in com.oplus.statistics.rom com.oplus.onetrace com.oplus.midas com.oplus.qualityprotect; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done'
  },
  { key: 'disable_telemetry_cloud', icon: 'cloud_sync--outlined', title: '消息推送与云通道',
    desc: '禁用 HeyTap 消息推送、oppo推送、灵犀泛在、运营商自动注册等 6 个常驻数据回传包',
    deps: '⚠️ 连带影响：com.heytap.htms 是 HeyTap 消息/推送通道，禁用后可能收不到欢太与部分系统消息通知；com.heytap.mcs（oppo推送）为消息云通道，与之关联。其余 4 项 mydevices/pantanal.ums/ctautoregist/thirdkit 中，pantanal.ums 是小布建议/AI 建议卡片本体（航班、火车、外卖、快递、乘车码、打车履约卡），禁用后这些卡片消失——这是本组唯一明显有感的项；mydevices（设备互联云）、ctautoregist（运营商自动注册）、thirdkit（三方能力服务）日常使用基本无感。本组【不】包含 com.oplus.location（定位，核心功能）与便签/时钟/模糊/手势等用户可见功能。',
    pkgs: ['com.heytap.htms', 'com.heytap.mcs', 'com.heytap.mydevices', 'com.oplus.pantanal.ums', 'com.oppo.ctautoregist', 'com.oplus.thirdkit'],
    subNames: ['HeyTap 消息推送', 'oppo推送', 'HeyTap 设备互联云', '小布建议（卡片）', '运营商自动注册', '三方兼容服务'],
    subDescs: [
      'HeyTap 消息推送通道（htms），承载欢太商店与部分系统消息的实时推送下发。',
      'oppo推送（com.heytap.mcs，原 HeyTap 消息云服务），OPPO 应用消息的云端下发通道，负责经 OPPO 服务器向应用转送通知与运营消息。',
      'HeyTap 设备互联云（mydevices），账号下多设备互查与云端互联的通道。',
      '小布建议 / AI 建议卡片服务（pantanal.ums）：卡片内容来自它自带的 host_less_card_config.json（航班、火车、外卖、快递、地铁乘车码、打车履约卡等）；CardComponentService 被桌面与 SystemUI 绑定，DecisionService 被 metis 绑定。',
      '运营商自动注册组件（ctautoregist），开机后自动向运营商/厂商上报设备信息。',
      '三方兼容服务（thirdkit），为部分三方应用提供兼容适配的常驻组件，禁用后常见应用基本无感。'
    ],
    subDetails: [
      '原理：禁用后欢太与部分系统消息的推送通道断开，不再后台拉取消息与唤醒。\n\n代价：可能收不到欢太商店活动与部分系统通知；IM 类应用自建推送不受影响。',
      '原理：禁用后 OPPO 推送通道与云端配置拉取停止，不再接收经 OPPO 服务器下发的应用消息。\n\n代价：依赖 OPPO 推送的应用通知与运营消息收不到；App 自建推送、IM 直连不受影响。',
      '原理：禁用后设备互联云的注册与心跳停止，账号下设备互联链路断开。\n\n代价：跨设备查找/云端互联不可用；本机功能不受影响。',
      '原理：禁用后卡片服务、决策服务与 seeding 配置广播停止，桌面、负一屏与流体云里的这些卡片不再生成。\n\n代价：小布建议卡片（含高德、滴滴打车履约卡）消失；本机应用功能不受影响。',
      '原理：禁用后开机不再自动执行运营商/厂商注册上报，减少无谓网络请求。\n\n代价：运营商侧设备注册与统计缺失；通话短信等通信功能不受影响。',
      '原理：禁用后三方兼容能力通道停止，不再后台常驻。\n\n代价：依赖该通道的三方兼容特性可能缺失；常见应用无感。'
    ],
    detail: '原理：禁用 htms、mcs、mydevices、pantanal.ums、ctautoregist、thirdkit 6 个包。\n\n启动链（实测）：htms 的 OmsService 是消息通道；mcs 的 McsSdkService 与 OplusNotificationAssistant 负责应用消息下发与通知助手；pantanal.ums 的 CardComponentService 被 com.android.launcher 与 com.android.systemui 绑定、DecisionService 被 com.oplus.metis 绑定（act=com.oplus.ums.BIND_INTENT_SERVICE），SeedingBroadcastReceiver 管卡片配置广播；mydevices 的 AppSdkService、DeviceCenterProvider 管设备互联云；ctautoregist 的 RegisterReceiver 开机注册；thirdkit 的 NetworkService、AppPushMessageService 做兼容与故障上报。\n\n效果：上述绑定与注册全部失效。\n\n代价：pantanal.ums 是小布建议/AI 建议卡片本体（航班、火车、外卖、快递、地铁乘车码、耳机卡、高德与滴滴打车履约卡都在它的 host_less_card_config.json 里），禁用后这些卡片消失；htms/mcs 断后部分系统与三方消息收不到；mydevices 断后设备云互联不可用；ctautoregist 不再向运营商注册设备。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.heytap.htms" && echo disabled || echo enabled',
    verifyCmd: 'for p in com.heytap.htms com.heytap.mcs com.heytap.mydevices com.oplus.pantanal.ums com.oppo.ctautoregist com.oplus.thirdkit; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done; echo "== persistent 标记（persistent=1 的禁用后进程存活到重启，属正常）=="; for p in com.heytap.htms; do echo "  $p: $(dumpsys package $p 2>/dev/null | grep -m1 "flags=" | grep -o PERSISTENT || echo 非persistent)"; done; echo "== 残留进程 =="; ps -A -o PID,NAME 2>/dev/null | grep -E "heytap.htms|heytap.mcs|heytap.mydevices|pantanal.ums|ctautoregist|oplus.thirdkit" || echo "  (无残留)"'
  },
  { key: 'block_cloud_hosts', icon: 'cloud_off--outlined', title: '云控域名拦截',
    desc: '模块自带 hosts 覆盖，拦掉云控配置下发域名（不依赖 bindhosts）',
    detail: '原理：把 3 个域名（andesbrain-ai-cn.heytapmobi.com、htms.heytapmobi.com、htms.heytapmobile.com）解析到 0.0.0.0，追加进当前生效的 hosts 后 bind 覆盖 /system/etc/hosts；先合并已有规则，不改写系统文件。\n\n启动链：DNS 查询由 netd 读 /system/etc/hosts；被拦域名解析到 0.0.0.0 后连接直接失败。备用域名 htms.heytapmobile.com 必须一起拦，否则主域失败后 SDK 会回退到它。\n\n效果：云控 AI 配置与 HeyTap 上报通道拉不到数据，只能用本地默认值。\n\n代价：基本无感——htms 本体已被「消息推送与云通道」禁用；只有你重新启用它时，才会看到请求失败后的重试。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'grep -q " htms.heytapmobi.com$" /system/etc/hosts 2>/dev/null && echo blocked || echo clean',
    verifyCmd: 'echo "== 标记段（期望 2 行 = 开始+结束）=="; grep -cF "云控域名" /system/etc/hosts 2>/dev/null; echo "== 域名（期望全部 blocked）=="; for d in andesbrain-ai-cn.heytapmobi.com htms.heytapmobi.com htms.heytapmobile.com; do if grep -q " $d$" /system/etc/hosts 2>/dev/null; then echo "$d:blocked"; else echo "$d:pass"; fi; done; echo "== 挂载层 =="; grep " /system/etc/hosts " /proc/mounts 2>/dev/null | head -2; echo "== 合并源文件 =="; ls -l /data/adb/logd_disabler/hosts.cloud 2>/dev/null || echo "(未生成)"'
  },
  { key: 'block_scene_hosts', icon: 'visibility_off--outlined', title: '场景与短信推广拦截',
    desc: '拦掉场景卡片、运营位与短信推广域名（有取舍：卡片/运营入口不再刷新）',
    detail: '原理：把 7 个域名解析到 0.0.0.0：scene.dc.oppomobile.com、sms.ads.heytapmobi.com、traffic-operation-cn.allawntech.com、tips-h5.coloros.com、oms-forward-cn.heytapmobi.com、tips.apps.oppomobile.com、tipsfs.oppomobile.com，走同样的 hosts 合并覆盖。\n\n启动链：sceneservice 从 scene.dc 拉场景规则与卡片内容；运营位与角标由 traffic-operation 下发（全量扫描 19 个包引用）；Tips 弹窗走 tips-h5 与 tips 系文件服务；oms-forward 是运营消息转发（按命名推断，未抓包）。\n\n效果：这四类内容不再刷新，短信里的推广链接也打不开。\n\n代价：这是本组唯一有感的取舍——出行、快递、日程类场景卡片会停更；负一屏是另一个应用，与本项无关。流体云卡片是否走这些域名未实测。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'grep -q " scene.dc.oppomobile.com$" /system/etc/hosts 2>/dev/null && echo blocked || echo clean',
    verifyCmd: 'echo "== 域名（期望全部 blocked）=="; for d in scene.dc.oppomobile.com sms.ads.heytapmobi.com traffic-operation-cn.allawntech.com tips-h5.coloros.com oms-forward-cn.heytapmobi.com tips.apps.oppomobile.com tipsfs.oppomobile.com; do if grep -q " $d$" /system/etc/hosts 2>/dev/null; then echo "$d:blocked"; else echo "$d:pass"; fi; done; echo "== 场景服务进程（被拦后仍会运行，只是拉不到数据）=="; pidof com.coloros.sceneservice 2>/dev/null || echo stopped'
  },
  { key: 'block_sdk_telemetry', icon: 'block--outlined', title: '遥测域名拦截',
    desc: '拦掉第三方 SDK 与厂商埋点的日志、统计、广告上报、用户反馈域名（71 个）',
    detail: '原理：把 71 个第三方与厂商埋点域名解析到 0.0.0.0，与本组其它项共用 hosts 合并覆盖。\n\n启动链：各 SDK 在自己的上报点按域名建连（友盟 errlog 系、字节 apmlog/rtlog、腾讯 h.trace.qq 与 otheve.beacon.qq、Bugly astat.bugly 系、支付宝 mdap 系、OPPO 广告 adx/cpc 系、巨量 ad.oceanengine）；拦后建连失败，SDK 侧表现为超时重试。\n\n效果：日志、统计、广告归因、崩溃上报都发不出去。\n\n代价：系统「意见反馈」提交会失败（rest-cn-feedback / static-cn-feedback，各 52 个包引用）；友盟推送的到达率统计会缺（推送通道本身不受影响）。域名来自静态扫描，未逐个抓包实测。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'grep -q " errlog.umeng.com$" /system/etc/hosts 2>/dev/null && echo blocked || echo clean',
    verifyCmd: 'echo "== 域名（期望全部 blocked）=="; for d in errlog.umeng.com errlogos.umeng.com errnewlog.umeng.com errnewlogos.umeng.com offmsg.umeng.com aspect-upush.umeng.com msg.umengcloud.com alogus.umeng.com alogsus.umeng.com apmlog.snssdk.com rtapplog.snssdk.com rtlog.snssdk.com cgp.snssdk.com h.trace.qq.com otheve.beacon.qq.com astat.bugly.qcloud.com astat.bugly.cros.wr.pvp.net cgi.qplus.com rttgpsreport.map.qq.com mdap.alipaylog.com cn-hangzhou-mas-log.cloud.alipay.com adx.ads.oppomobile.com ad.oceanengine.com athena-api.oceanengine.com api-audit.heytapmobi.com ilogkit-service-cn.allawntech.com u.bot.heytapmobi.com bugtrace.3g.qq.com stat.huluxia.com kernellog.browser.heytapmobi.com dev-xlog-service.wanyol.com logu.hpplay.cn collect.ux.21cn.com mdap.alipay.com mdap.mpaas.cn-hangzhou.aliyuncs.com loggw-extiny.alipay.com rtlog.zijieapi.com toblog-alink.ctobsnssdk.com tobapplog.volceapplog.com toblog.volceapplog.com cnlogs.umeng.com ulogs.umeng.com ulogs.umengcloud.com plbslog.umeng.com pslog.umeng.com preulogs.umeng.com apiinit.amap.com log.qchannel03.cn epoch-cn.cdo.heytapmobi.com epoch.cdo.oppomobile.com nearby.dc.oppomobile.com cort-report-cn.heytapmobi.com ocloud-webdata-cn.heytapmobi.com mdp-usertrace-cn.wanyol.com usertrace-inter-cn.wanyol.com rest-cn-feedback.heytapmobi.com static-cn-feedback.heytapmobi.com mdp-usertrace-cn.heytapmobi.com screen-report-cn.allawntech.com ua.prof.oppo.com stg-data.ads.heytapmobi.com adx.ads.heytapmobi.com adsfs.oppomobile.com uapi.ads.heytapmobi.com ssp-adx.ads.heytapmobi.com cl-data.ads.heytapmobi.com push-ads-cn.heytapmobi.com bact.cpc.heytapmobi.com u.cpc.heytapmobi.com cpc-assets-cn.heytapmobi.com cpc-message-cn.heytapmobi.com; do if grep -q " $d$" /system/etc/hosts 2>/dev/null; then echo "$d:blocked"; else echo "$d:pass"; fi; done; echo "== 标记段（期望 2 行）=="; grep -cF "云控域名" /system/etc/hosts 2>/dev/null'
  }
 ]},
{ group: '性能优化', groupIcon: 'rocket_launch--outlined', items: [
  { key: 'memory_io_optimization', icon: 'speed--outlined', title: '内存优化',
    desc: '调整调度统计与缓存回收倾向',
    detail: '原理：写两个内核参数——/proc/sys/kernel/sched_schedstats 0（关调度统计）、/proc/sys/vm/vfs_cache_pressure 50（更倾向保留 dentry/inode 缓存）；关闭时回写 1 / 100。\n\n启动链：sysctl 直接作用于内核，由 service.sh 在 late_start 写入并回读校验；没有 init 守护参与，也不与厂商脚本抢（同名的 post_boot 脚本不写这两项）。\n\n效果：调度热路径少一次 static-key 分支；内存压力下更愿意保文件缓存。收益量级小，属温和微调。\n\n代价：sched_stat_* tracepoint 失效，perfetto / simpleperf 拿不到每线程等待与睡眠统计（/system/etc/init/atrace.rc 打开它正是为此）。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'v=$(cat /proc/sys/kernel/sched_schedstats 2>/dev/null); test "$v" = "0" && echo ok || echo "fail($v)"',
    verifyCmd: 'echo "schedstats=$(cat /proc/sys/kernel/sched_schedstats 2>/dev/null)"; echo "vfs_cache_pressure=$(cat /proc/sys/vm/vfs_cache_pressure 2>/dev/null)"'
  },
  { key: 'disable_thermal_control', icon: 'sports_esports--outlined', title: '去温控',
    desc: '中和 Oplus 温控档位表，解除 CPU/GPU 降频限制',
    detail: '原理：开机时（post-fs-data，早于系统服务启动）读出 /odm/etc/temperature_profile/sys_thermal_control_config.xml，动态生成一份中和副本——把全部 gear_config 块（通用档位表 globalPolicy + 场景表 specificScene）中 tempGear ≤ 9 的 cpu / gpu 改成 -1（即不降频），其余字段与 10 以上档位原样保留；校验通过后按原文件上下文 chcon 并 bind 覆盖。com.oplus.battery 之后首次读取即拿到中和版，所以必须重启才生效。另外保留两项兜底：白名单 thermal zone 置 disabled + cooling device 的 cur_state 清零，以及 persist.sys.oiface.enable=0（本机实测这两项对降频无效，仅在部分机型可能起作用）。\n\n启动链（2026-12-13 实测）：真正下发降频的是 com.oplus.battery 读这张档位表 → Oplus 性能 HAL → vendor.qti.hardware.limits 把 cpufreq 上限写成表里的 cpulevel。本机内核 cooling_device 与 cpufreq 的绑定数为 0，thermal-engine 也无规则句柄，所以只改 /sys/class/thermal 对降频无效——旧版"禁了 zone 却照样掉频"就是这个原因。\n\n效果（本机实测）：原表满载皮肤约 53°C 即掉到 L2（policy0/2/5/7 = 1920/2438/2438/1939MHz）；中和到 tempGear ≤ 7 时，56.4°C 仍会进 gear8 掉 L2，所以默认放到 ≤ 9；中和到 ≤ 9 后皮肤 54~56°C、cpuss 87~88°C 不再出现 L2。10 以上档位保留原厂策略（充电限流、降亮度、禁摄像头/手电、限制 modem 等一并保留，本项只改 cpu/gpu 两个字段）。\n\n已知残余（非温控表造成）：满载刚起的 20~90 秒内，gold/titanium/prime 常停在 2572/2572/2169MHz（这几个值来自档位表里 thermal_cpulevel 的 boostCeiling，属原厂基线行为，未开本项时同样出现，随后会自行放开到满频）。\n\n边界：GPU 降频与长时间游戏未实测；框架热状态（CPU/GPU 95/115°C）与硬件断电保护不受影响。\n\n代价：⚠️ 高风险。机身与电池持续高温，加速老化，长期有鼓包风险；除硬件最后一道断电保护外没有软件降温手段。\n\n回滚：关闭本项后重启（不再挂载中和表），或卸载模块（先 umount 再清理）。',
    checkCmd: 'f=/odm/etc/temperature_profile/sys_thermal_control_config.xml; n=/data/adb/logd_disabler/thermal_neutral.xml; a=$(md5sum "$f" 2>/dev/null | cut -d" " -f1); b=$(md5sum "$n" 2>/dev/null | cut -d" " -f1); if [ -n "$a" ] && [ "$a" = "$b" ]; then echo neutralized; elif [ -n "$a" ] && grep -qF " $f " /proc/self/mountinfo 2>/dev/null; then echo mounted_diff; else echo stock; fi',
    verifyCmd: 'f=/odm/etc/temperature_profile/sys_thermal_control_config.xml; n=/data/adb/logd_disabler/thermal_neutral.xml; echo "== A. 生效判据 = 内容比对（/proc/mounts 在 KSU 下不可靠，实测有看不到 bind 的情况）=="; a=$(md5sum "$f" 2>/dev/null | cut -d" " -f1); b=$(md5sum "$n" 2>/dev/null | cut -d" " -f1); echo "  odm_md5=${a:-读不到}"; echo "  copy_md5=${b:-未生成}"; if [ -n "$a" ] && [ "$a" = "$b" ]; then echo "  → neutralized（系统现在读到的就是中和表）"; else echo "  → stock（按出厂温控运行）"; fi; echo "  mountinfo=$(grep -cF " $f " /proc/self/mountinfo 2>/dev/null) 条（仅对照；0 条也不代表未生效）"; echo "== B. 实际读到的档位表 =="; echo "gear_total=$(grep -c "<gear_config" "$f" 2>/dev/null)"; echo "cpu_off=$(grep -c "cpu=\"-1\"" "$f" 2>/dev/null)"; echo -n "gear5 (期望 cpu=-1): "; grep -m1 "tempGear=\"5\"" "$f" 2>/dev/null | cut -c1-115; echo -n "gear9 (期望 cpu=-1，在 ≤9 中和范围内): "; grep -m1 "tempGear=\"9\"" "$f" 2>/dev/null | cut -c1-115; echo -n "gear10 (期望保留原档 cpu=6): "; grep -m1 "tempGear=\"10\"" "$f" 2>/dev/null | cut -c1-115; echo "== C. Battery（改表后必须重启才重读）=="; echo "pid=$(pidof com.oplus.battery 2>/dev/null)"; echo "== D. 兜底档位 =="; echo "oiface=$(getprop persist.sys.oiface.enable 2>/dev/null)"; n=0; for z in /sys/class/thermal/thermal_zone*; do grep -q "^disabled" "$z/mode" 2>/dev/null && n=$((n+1)); done; echo "zones_disabled=$n"; echo "== E. 四簇当前上限（满频值 2265600/3148800/2956800/3302400）=="; for p in 0 2 5 7; do echo "  policy$p max=$(cat /sys/devices/system/cpu/cpufreq/policy$p/scaling_max_freq 2>/dev/null)"; done'
  }
 ]},
{ group: '可选禁用服务', groupIcon: 'apps--outlined', items: [
  { key: 'disable_health_services', icon: 'favorite--outlined', title: '健康服务',
    desc: '关闭健康 App 后台，健康数据不再自动记录',
    pkgs: ['com.oplus.healthservice'],
    subNames: ['健康服务'],
    detail: '原理：禁用 com.oplus.healthservice。\n\n启动链：它有 BootCompleteReceiver（开机自启）与 StepProvider（计步数据出口）；健康 App、锁屏与桌面计步卡片都通过这个 provider 取数。\n\n效果：计步采集与数据提供停止，健康 App 打不开。\n\n代价：健康记录与计步卡片不可用；其它 App 查询 StepProvider 失败后的降级行为未实测。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.healthservice" && echo disabled || echo enabled',
    verifyCmd: 'for p in com.oplus.healthservice; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done'
  },
  { key: 'disable_network_monitoring', icon: 'monitor_heart--outlined', title: '流量监控',
    desc: '关闭流量统计与数据上报',
    pkgs: ['com.oplus.trafficmonitor', 'com.oplus.dmp'],
    subNames: ['流量监控', '数据管理平台 DMP'],
    subDescs: [
      '系统流量统计服务（trafficmonitor），按应用累计流量并驱动套餐提醒与后台流量管理。',
      '数据管理平台（DMP），汇总设备使用数据，供推荐、搜索与 AI 等上层取用（queries 里含 metis、aimemory、speechassist、quicksearchbox）。'
    ],
    subDetails: [
      '原理：禁用后流量统计与套餐提醒数据停止累计，后台流量管理不再运行。\n\n代价：设置里的流量统计/套餐提醒不可用；上网本身不受影响。',
      '原理：禁用后数据汇聚与分发停止，依赖它的上层取数失败。\n\n代价：推荐、搜索建议与 AI 数据可能降级（未逐个实测）；无功能面影响。'
    ],
    detail: '原理：禁用 trafficmonitor 与 dmp 两个包。\n\n启动链：trafficmonitor 靠 NetConnectChangeReceiver 监听网络切换、PushMessageService 接收推送，累计每应用流量并经 TrafficOAssistService 对外提供；dmp 是数据平台（WorkManager 任务 + FileProvider），被 metis、aimemory、speechassist、quicksearchbox 等一批包 queries。\n\n效果：流量统计与后台流量管理停止；dmp 的数据汇聚与分发停。\n\n代价：设置里的流量统计、套餐提醒、后台流量限制失效；依赖 dmp 的推荐/搜索/AI 数据可能降级（未逐个实测）。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.trafficmonitor" && echo disabled || echo enabled',
    verifyCmd: 'for p in com.oplus.trafficmonitor com.oplus.dmp; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done'
  },
  { key: 'disable_gamespace', icon: 'sports_esports--outlined', title: '游戏空间',
    desc: '关闭游戏空间与应用增强服务',
    pkgs: ['com.oplus.games', 'com.oplus.cosa'],
    subNames: ['游戏空间', '应用增强与游戏中心'],
    subDescs: [
      '游戏空间应用本体（games），提供游戏列表、游戏模式与游戏工具入口。',
      '应用增强与游戏中心（cosa），为游戏提供性能调度与运行增强能力。'
    ],
    subDetails: [
      '原理：禁用后游戏空间入口与游戏模式后台停止。\n\n代价：游戏空间 App 打不开，游戏工具箱/游戏模式不可用；游戏本体不受影响。',
      '原理：禁用后游戏性能增强与游戏中心辅助服务停止。\n\n代价：游戏内增强（性能调度/网络优化）失效；游戏可正常游玩。'
    ],
    detail: '原理：禁用 games 与 cosa。\n\n启动链：games 有 AccountSdkProvider、AddAssistantIconNotifyService、手柄 KeyMapProvider 等组件，是游戏空间与游戏中心的入口；cosa 靠 OplusBootReg 开机注册，并向游戏提供 HyperBoostService、CosaGameSdkService、CosaAMTService（游戏 App 绑定它拿性能调度）。\n\n效果：游戏空间入口与 HyperBoost 加速通道停。\n\n代价：游戏空间、游戏工具箱、游戏内性能增强不可用；帧率与温控策略退回系统默认（差值未实测）。游戏本体可正常玩。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.games" && echo disabled || echo enabled',
    verifyCmd: 'for p in com.oplus.games com.oplus.cosa; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done'
  },
  { key: 'disable_wallet_services', icon: 'account_balance_wallet--outlined', title: '钱包服务',
    desc: '关闭钱包与安全支付',
    pkgs: ['com.oplus.pay', 'com.coloros.securepay'],
    subNames: ['安全支付', '支付安全组件'],
    subDescs: [
      '钱包支付服务（com.oplus.pay），负责钱包余额与支付下单等后台能力。',
      '支付安全组件（coloros.securepay），为支付场景提供安全环境与加固检测。'
    ],
    subDetails: [
      '原理：禁用后钱包支付后台服务停止，不再发起支付相关请求。\n\n代价：钱包 App 支付/余额功能不可用；微信、支付宝等三方支付走各自通道，不受影响。',
      '原理：禁用后支付安全环境检测停止，支付场景的安全加固不再运行。\n\n代价：钱包类支付失去安全组件加固；三方支付有各自安全体系，不受影响。'
    ],
    detail: '原理：禁用 com.oplus.pay 与 com.coloros.securepay。\n\n启动链：pay 有 AliPayCallbackActivity、MqqPayCallbackActivity、QRCodePayActivity 三个支付回调入口与 PushBroadcastReceiver（推送唤起支付结果）；securepay 是 WorkManager 型安全组件（ConstraintProxy 系列）加多个 provider，queries 指向 phonemanager、securityguard、deepthinker、metis、pantanal.ums。\n\n效果：钱包支付回调与支付安全环境检测停。\n\n代价：OPPO 钱包的支付与余额不可用；微信、支付宝、银联走各自通道不受影响。若某应用用 securepay 做环境校验，可能提示风险（未实测）。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.pay" && echo disabled || echo enabled',
    verifyCmd: 'for p in com.oplus.pay com.coloros.securepay; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done'
  },
  { key: 'disable_backup_services', icon: 'cloud_upload--outlined', title: '备份与云服务',
    desc: '关闭备份与云同步',
    pkgs: ['com.oplus.wifibackuprestore', 'com.heytap.cloud'],
    subNames: ['WiFi 备份恢复', '云服务'],
    subDescs: [
      'WiFi 备份恢复组件（wifibackuprestore），换机时通过 WiFi 直连迁移热点与配置数据。',
      'HeyTap 云服务（heytap.cloud），负责相册/联系人/设置的云端同步与备份。'
    ],
    subDetails: [
      '原理：禁用后换机 WiFi 直连备份通道停止，不再后台监听迁移请求。\n\n代价：新机换机的 WiFi 备份恢复不可用；日常联网不受影响。',
      '原理：禁用后云端同步与备份任务停止，不再后台上传数据。\n\n代价：云相册/云联系人同步与云备份不可用；依赖云端的换机恢复受限。'
    ],
    detail: '原理：禁用 wifibackuprestore 与 heytap.cloud。\n\n启动链：wifibackuprestore 有 WifiSettingsBRPluginService、CloudSyncService 与 msp 推送回调服务，负责换机时 WiFi 直连迁移；heytap.cloud 有 CloudFileProvider、CloudShareAlbumService、BackUpAllActivity，是云相册与云备份本体。\n\n效果：换机备份与云端同步任务停。\n\n代价：云相册、云联系人、云备份与换机恢复不可用；已上传到云端的数据不会被删除。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.heytap.cloud" && echo disabled || echo enabled',
    verifyCmd: 'for p in com.oplus.wifibackuprestore com.heytap.cloud; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done'
  },
  { key: 'disable_ai_assistants', icon: 'smart_toy--outlined', title: 'AI 智能助手',
    desc: '关闭 AI 记忆/写作/组件/智慧能力/小布识屏等',
    deps: '⚠️ 连带影响：AI 记忆/小组件/写作等前端依赖 aiunit（推理）与 deepthinker（画像）。只保留前端而禁用引擎时，AI 功能将不可用（若整组禁用则无影响）；colordirect 被禁用后，识屏取词、直达服务、侧边卡片与流体云面板入口都会失效。注意 O Brain（obrain）是 MIDAS 埋点宿主，不是 AI 引擎。',
    depsKeep: { engine: ['com.oplus.aiunit', 'com.oplus.metis', 'com.oplus.deepthinker'], hint: '⚠️ 连带警示：你保留了部分 AI 前端组件（如 AI 记忆/小组件），但 aiunit（端侧推理）、metis（决策）、deepthinker（用户画像与事件）已被禁用，保留的 AI 功能多半不可用。建议一并恢复，或干脆整组禁用。' },
    pkgs: ['com.oplus.aimemory', 'com.oplus.aiunit', 'com.oplus.aiwidgets', 'com.oplus.aiwriter', 'com.oplus.metis', 'com.oplus.obrain', 'com.oplus.deepthinker', 'com.coloros.colordirectservice'],
    subNames: ['AI 记忆', 'AI 能力', 'AI 小组件', 'AI 写作', '用户行为记录与AI推荐', 'O Brain', '智慧能力服务', '小布识屏相关组件'],
    subDescs: [
      'AI 记忆数据服务（aimemory），采集并索引用户内容供「AI 记忆」功能检索。',
      'AI 单元能力包（aiunit），承载端侧 AI 推理能力，供各 AI 功能调用。',
      'AI 小组件服务（aiwidgets），驱动桌面 AI 卡片的内容生成与刷新。',
      'AI 写作服务（aiwriter），为输入法/备忘等场景提供文本生成与润色。',
      'metis 智能决策引擎，采集用户行为并计算推荐决策，为 Breeno 与场景服务提供推荐依据。',
      'O Brain（obrain）：MIDAS 埋点与 OStats 的落地宿主，MIDASService、MIDASBootCompletedRecevier、nearx TrackEventProvider 都在这里，不是 AI 功能引擎。',
      '智慧能力服务（deepthinker）：EventHubService 与用户画像 provider，向场景与推荐提供画像/摘要数据。',
      '小布识屏相关组件（colordirectservice）：ColorTextAccessibilityService 取屏、InvokeEntranceService 与 SeedlingActionProvider 提供直达服务与卡片；DirectServicesManagerClient 被 exsystemservice 以 APP_SWITCH_NOTIFY 调用。'
    ],
    subDetails: [
      '原理：禁用后 AI 记忆的数据采集与索引停止，记忆库不再增长。\n\n代价：「AI 记忆」查不到新内容；已有数据不再处理。',
      '原理：禁用后端侧 AI 能力服务停止，依赖它的 AI 功能失去引擎。\n\n代价：依赖 aiunit 的 AI 功能不可用；系统常规功能不受影响。',
      '原理：禁用后 AI 小组件的内容生成与刷新停止。\n\n代价：桌面 AI 小组件不再更新，可能显示空白或占位。',
      '原理：禁用后 AI 写作的生成服务停止，写作助手不可唤起。\n\n代价：AI 写作/润色不可用；普通输入不受影响。',
      '原理：禁用后用户行为记录与 AI 决策推荐链路停止，不再为上层提供推荐分。\n\n代价：负一屏/桌面等处的智能推荐变差或消失；无功能面影响。',
      '原理：禁用后 MIDAS 埋点、开机统计与 track 事件库停止写入。\n\n代价：厂商侧失去这批统计数据（对使用无感）；AI 记忆/写作/小组件的后端不是它，禁它不会让这些功能失效。',
      '原理：禁用后 EventHub 事件与用户画像数据断供，依赖画像的建议与摘要接口失效。\n\n代价：智慧建议、摘要类功能不可用；常规操作不受影响。',
      '原理：禁用后取词、直达服务与卡片入口停止，APP_SWITCH_NOTIFY 调用无人接收。\n\n代价：识屏/翻译取词、侧边卡片、流体云面板入口失效；与 travelengine 的导航适配链也会断。'
    ],
    detail: '原理：禁用 8 个包：aimemory、aiunit、aiwidgets、aiwriter、metis、obrain、deepthinker、colordirectservice。\n\n启动链（实测）：metis 的 ContextAwareService 自启，PushDataService 被 com.heytap.mcs 绑定，OplusAppServicesManagerClient 被 com.heytap.accessory 绑定，pantanal.ums 的 DecisionService 反向绑定它；colordirectservice 被 exsystemservice 以 APP_SWITCH_NOTIFY 调用，并提供 ColorTextAccessibilityService 与 SeedlingActionProvider；aimemory 有 FluidCloudHostProvider、BillCardWidgetProvider；aiunit 有 AIUnitService 与 AIUnitProvider，被相机、图库、翻译、笔记等 queries；obrain 是 MIDAS 埋点主体（MIDASService + nearx TrackEventProvider）；deepthinker 有 EventHubService 与用户画像 provider。\n\n效果：上述服务、provider 与绑定全部失效。\n\n代价：AI 记忆/写作/小组件、AIGC、识屏取词、小布识屏、负一屏与场景推荐都会停；colordirect 的直达服务、侧边卡片、流体云面板入口一并消失。另注意 metis 同时被推送（mcs）与设备快连（accessory）绑定，禁它是否影响推送回调与快连未实测。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.aimemory" && echo disabled || echo enabled',
    verifyCmd: 'for p in com.oplus.aimemory com.oplus.aiunit com.oplus.aiwidgets com.oplus.aiwriter com.oplus.metis com.oplus.obrain com.oplus.deepthinker com.coloros.colordirectservice; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done'
  },
  { key: 'disable_voice_assistants', icon: 'record_voice_over--outlined', title: '语音助手',
    desc: '关闭语音助手与唤醒',
    deps: '⚠️ 连带影响：TTS 无障碍引擎被禁用后，系统朗读/无障碍播报功能将失效；语音唤醒组件被禁用后，小布语音助手只能手动打开使用。',
    pkgs: ['com.oplus.ovoicemanager', 'com.oplus.ovoicemanager.wakeup', 'com.heytap.speechassist', 'com.oplus.ttsaccessibilityengine'],
    subNames: ['语音服务管理组件', '语音唤醒组件', '小布语音助手', 'TTS 无障碍引擎'],
    subDescs: [
      '小布语音管理组件（ovoicemanager），负责语音服务的进程管理与配置调度（与下行唤醒组件成对）。',
      '语音唤醒组件（ovoicemanager.wakeup），低功耗监听「小布小布」唤醒词的服务。',
      '小布语音助手主程序（speechassist），负责语音识别与语音助手主服务。',
      'ColorOS TTS 朗读引擎（ttsaccessibilityengine），为系统朗读/无障碍播报提供语音合成。'
    ],
    subDetails: [
      '原理：禁用后语音服务管理框架停止，语音助手无法被唤起。\n\n代价：小布语音助手不可用；通话录音等独立音频功能不受影响。',
      '原理：禁用后唤醒词监听停止，麦克风不再为唤醒常开。\n\n代价：语音唤醒失效，只能手动打开小布；待机功耗略有收益。',
      '原理：禁用后语音识别与助手主服务停止，语音请求不再处理。\n\n代价：小布语音助手彻底不可用；其无障碍服务随包停用（当前设备未启用该服务，无额外影响）。',
      '原理：禁用后系统文本转语音引擎下线，朗读请求无引擎可用。\n\n代价：系统朗读/无障碍播报失效；不使用朗读功能则无感（详见卡片连带警示）。'
    ],
    detail: '原理：禁用 ovoicemanager、ovoicemanager.wakeup、speechassist、ttsaccessibilityengine 4 个包。\n\n启动链：wakeup 有 OVSBootupReceiver（开机自启）、OVoiceManagerService 与 OVMSInfoProvider，负责低功耗唤醒词监听并把请求交给 speechassist；speechassist 用 KeepLiveService 常驻、DragStartService 接拖拽入口；ovoicemanager 的 OVoiceSkillService 提供技能调度；ttsaccessibilityengine 的 TtsService 是系统 TTS 引擎，由 TextToSpeech 绑定。\n\n效果：唤醒词监听、语音识别与 TTS 合成全部停。\n\n代价：小布语音助手不可用；系统朗读与无障碍播报失去引擎（除非另装第三方 TTS）；麦克风不再为唤醒常开，省电幅度未量化。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.ovoicemanager" && echo disabled || echo enabled',
    verifyCmd: 'for p in com.oplus.ovoicemanager com.oplus.ovoicemanager.wakeup com.heytap.speechassist com.oplus.ttsaccessibilityengine; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done'
  },
  { key: 'disable_theme_services', icon: 'palette--outlined', title: '主题和个性化服务',
    desc: '关闭主题商店/锁屏时钟组件/乐划锁屏',
    deps: '⚠️ 连带影响：锁屏时钟/个性化时钟组件与"锁屏样式小组件"相互依赖，只保留其中部分可能导致锁屏界面异常（时钟不显示等）。注：锁屏助手(com.coloros.lockassistant)为 persistent 系统保护应用，pm 无法禁用，已从本组移除。',
    pkgs: ['com.oplus.themestore', 'com.heytap.themestore', 'com.oplus.keyguard.clock.magazine', 'com.oplus.keyguard.clock.gallery', 'com.oplus.keyguard.clock.graffiti', 'com.oplus.keyguard.personality.clocks', 'com.oplus.keyguard.style.widgets', 'com.heytap.pictorial'],
    subNames: ['主题商店', '主题商店（欢太）', '锁屏杂志时钟', '锁屏图库时钟', '锁屏涂鸦时钟', '个性化时钟', '锁屏样式小组件', '乐划锁屏'],
    subDescs: [
      'OPPO 主题商店应用（oplus.themestore），下载主题、字体、息屏显示（AOD）素材的商店入口。',
      '欢太主题商店（heytap.themestore，无法卸载、仅可停用），负责欢太渠道的主题分发与更新。',
      '锁屏杂志时钟组件，提供杂志画报风格的锁屏时钟样式。',
      '锁屏图库时钟组件，提供相册图片背景的锁屏时钟样式。',
      '锁屏涂鸦时钟组件，提供涂鸦手写风格的锁屏时钟样式。',
      '个性化时钟集合组件（personality.clocks），承载可选的锁屏时钟合集。',
      '锁屏样式小组件（style.widgets），锁屏界面快捷部件的样式提供方。',
      '乐划锁屏（heytap.pictorial），锁屏页的资讯信息流推荐。'
    ],
    subDetails: [
      '原理：禁用后主题商店应用与其后台下载服务停止。\n\n代价：主题商店打不开，新主题/字体不可下载；已应用主题继续有效。',
      '原理：禁用后欢太渠道的主题分发与更新检查停止。\n\n代价：欢太渠道主题更新不可用；本地主题不受影响。',
      '原理：禁用后该时钟样式的渲染提供方下线，锁屏不再加载它。\n\n代价：若锁屏正用该样式，可能回退默认时钟或显示异常（依赖警示见卡片）。',
      '原理：禁用后图库时钟渲染提供方下线。\n\n代价：该样式不可用；锁屏样式相互依赖，可能连带异常（见卡片警示）。',
      '原理：禁用后涂鸦时钟渲染提供方下线。\n\n代价：该样式不可用；可能连带锁屏样式异常（见卡片警示）。',
      '原理：禁用后个性化时钟资源与提供方下线。\n\n代价：个性化时钟选择列表失效；可能出现锁屏时钟不显示（见卡片警示）。',
      '原理：禁用后锁屏样式与快捷部件资源下线。\n\n代价：锁屏快捷部件消失，存在样式切换异常风险（见卡片警示）。',
      '原理：禁用后乐划内容流拉取与展示停止，锁屏不再推送资讯。\n\n代价：锁屏资讯流消失（界面更清爽）；锁屏基础功能不受影响。'
    ],
    detail: '原理：禁用主题商店 2 个包 + 5 个锁屏时钟与样式包 + 乐划锁屏，共 8 个。\n\n启动链：主题商店自身有 ThemeApplyService 与主题相关 provider；5 个 keyguard 包的组件只有 InitializationProvider 加 queries（weather/health/calendar），说明它们是样式与资源包，由锁屏宿主按需加载（具体宿主未实测）；heytap.pictorial 有 KeepAliveService、PictorialAlarmReceiver、PictorialNotificationReceiver，是锁屏资讯流的常驻与定时拉取。\n\n效果：主题下载、锁屏样式资源、锁屏资讯流全部停。\n\n代价：已下载的主题与壁纸通常保留，但锁屏正在使用的样式可能回退默认或显示异常；只保留部分样式包时也可能出现时钟不显示（未逐个实测）。乐划锁屏关闭后锁屏更清爽。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.themestore" && echo disabled || echo enabled',
    verifyCmd: 'for p in com.oplus.themestore com.heytap.themestore com.oplus.keyguard.clock.magazine com.oplus.keyguard.clock.gallery com.oplus.keyguard.clock.graffiti com.oplus.keyguard.personality.clocks com.oplus.keyguard.style.widgets com.heytap.pictorial; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done; echo "属性:"; echo "mag=$(getprop persist.sys.lockscreen_magazine 2>/dev/null)"'
  },
  { key: 'disable_network_optimization', icon: 'wifi_tethering--outlined', title: '网络优化服务',
    desc: '关闭网络质量优化服务',
    deps: '⚠️ 连带影响：这 5 个包里前 4 个（networksense/cellularqoe/tai.wifiqoe/tai.borderpresearch）实测由常驻宿主 com.oplus.subsys 按 APK 路径加载，禁用不改变运行态；nearcomm 才是有真实组件的包（来电号码识别与骚扰标记）。\n\n⚠️ 实测补充（Ace5 / 2026-11）：宿主 subsys 不查 PMS 启用状态，实测包处于禁用态时进程照跑、9 个插件全部映射进内存，开关开/关两种状态重启后运行态无差异。因此本项对网络优化的收益未经证实，接近零。',
    pkgs: ['com.oplus.networksense', 'com.oplus.cellularqoe', 'com.oplus.tai.wifiqoe', 'com.oplus.tai.borderpresearch', 'com.oplus.nearcomm'],
    subNames: ['网络感知', '蜂窝网络质量', 'WiFi 质量', '边界预搜索', '来电号码识别'],
    subDescs: [
      '网络感知服务（networksense），持续评估网络状态供智能切换策略使用。',
      '蜂窝网络质量评估（cellularqoe），测量数据业务 QoE 指标供调度参考。',
      'WiFi 质量评估组件（tai.wifiqoe），评估 WiFi 弱信号与漫游质量。',
      '边界预搜索组件（tai.borderpresearch），提前探测可用网络链路，加快 WiFi/移动数据切换。',
      '来电号码识别服务（nearcomm）：NearInCallService 做来电号码识别与骚扰标记，另有 com.heytap.accessory.platform 的安装注册与连接回调接收器。'
    ],
    subDetails: [
      '原理：包禁用后不再被显式拉起；但实测其逻辑由常驻宿主 subsys 按 APK 路径加载，禁用不改变运行态。\n\n代价：无实际收益，网络感知照常运行。',
      '原理：同上，cellularqoe 只是插件包，宿主 subsys 仍加载它。\n\n代价：无实际收益；蜂窝侧 QoE 评估照常运行。',
      '原理：禁用该包只阻止它被显式拉起；评估逻辑由常驻宿主 com.oplus.subsys 按 APK 路径加载运行，实测禁用后仍在跑（见卡片实测补充）。\n\n代价：实际效果未经证实；正常连接不受影响。',
      '原理：同上，边界预搜索同样由 subsys 加载，包禁用不影响插件运行。\n\n代价：无实际收益；链路预搜索照常。',
      '原理：禁用后来电识别与标记停止，陌生号码不再显示骚扰、诈骗、快递外卖提示。\n\n代价：来电提示信息缺失；通话本身不受影响。'
    ],
    detail: '原理：禁用 networksense、cellularqoe、tai.wifiqoe、tai.borderpresearch、nearcomm 5 个包。\n\n启动链（实测）：前 4 个包 dumpsys 里没有任何组件，逻辑由常驻宿主 com.oplus.subsys 按 APK 路径直接加载（9 个插件映射进 /proc/<pid>/maps）；宿主不查 PMS 状态，包被禁用后 subsys 仍以 77 线程运行。nearcomm 是唯一有真实组件的：NearInCallService 做来电号码识别，另有 com.heytap.accessory.platform 的安装注册与连接回调接收器。\n\n效果：前 4 个包禁用后运行态无变化（收益约等于零）；nearcomm 禁用后来电识别与骚扰标记停。\n\n代价：陌生号码的骚扰、诈骗、快递外卖标记会消失；网络质量优化实际没停，别指望它提速或省电。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.networksense" && echo disabled || echo enabled',
    verifyCmd: 'for p in com.oplus.networksense com.oplus.cellularqoe com.oplus.tai.wifiqoe com.oplus.tai.borderpresearch com.oplus.nearcomm; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done'
  },
  { key: 'disable_security_services', icon: 'shield--outlined', title: '安全键盘与安全事件',
    desc: '关闭安全键盘与「安全事件」应用（安全中心 com.oplus.safecenter 不受影响）',
    deps: '⚠️ 连带影响：安全键盘被禁用后，支付/密码输入使用系统默认键盘（防侧录保护降低）；「安全事件」被禁用后，诈骗电话、可疑应用、支付风险记录与安装保护提示停止。安全中心（com.oplus.safecenter，含权限管理与应用锁）不在本项范围。建议保留本项不优化。',
    pkgs: ['com.oplus.securitykeyboard', 'com.coloros.securityguard'],
    subNames: ['安全键盘', '安全事件'],
    subDescs: [
      '安全键盘组件（securitykeyboard），支付/密码输入时接管输入框的防记录键盘。',
      '「安全事件」应用（coloros.securityguard），记录诈骗电话、可疑应用、支付风险，并提供安装保护；数据经 SecurityEventProvider / SecurityGuardProvider 暴露。'
    ],
    subDetails: [
      '原理：禁用后安全键盘不再接管敏感输入框，回落系统默认键盘。\n\n代价：支付/密码输入改用默认键盘，防侧录保护降低（建议保留本项不优化）。',
      '原理：禁用后安全事件记录、指令接收与广播停止。\n\n代价：诈骗与风险记录、安装保护提示消失；安全中心（权限管理/应用锁）不受影响（建议保留本项不优化）。'
    ],
    detail: '原理：禁用 securitykeyboard 与 coloros.securityguard。\n\n启动链：securitykeyboard 的 InputService 是输入法服务，系统在密码类输入框聚焦时切到它；securityguard 提供 SecurityEventProvider、SecurityGuardProvider、InstructionReceiver 与 SecurityBroadcastReciever，是「安全事件」的数据与指令通道。\n\n效果：安全键盘不再接管敏感输入框；安全事件记录与指令接收停。\n\n代价：密码输入回落默认键盘，防侧录保护降低；「安全事件」里的诈骗电话、可疑应用、支付风险记录与安装保护提示消失。安全中心是 com.oplus.safecenter，本项不禁它。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.securitykeyboard" && echo disabled || echo enabled',
    verifyCmd: 'for p in com.oplus.securitykeyboard com.coloros.securityguard; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done'
  },
  { key: 'disable_media_services', icon: 'movie--outlined', title: '录屏与媒体服务',
    desc: '关闭录屏/耳机返听/媒体控制/媒体加速',
    deps: '⚠️ 连带影响：录屏组件被禁用后系统录屏入口失效（第三方录屏 app 不受影响）；媒体控制被禁用后，通知栏媒体卡片/快捷控制不可用。',
    pkgs: ['com.oplus.screenrecorder', 'com.coloros.karaoke', 'com.oplus.mediacontroller', 'com.oplus.mediaturbo'],
    subNames: ['录屏', '耳机返听', '媒体控制', '媒体加速'],
    subDescs: [
      '系统录屏组件（screenrecorder），下拉开关与悬浮录屏的系统实现。',
      'K 歌耳机返听组件（coloros.karaoke），为 K 歌场景提供低延迟耳返。',
      '媒体控制（mediacontroller）：SlMediaService 与 SlMediaCardProvider 驱动媒体卡片（含 seedling 卡片），另带 FileShareProvider。',
      '媒体加速（mediaturbo）：MediaTurboService / MediaTurboExtendService 提供解码加速，VideoEnduringModeActivity 是「视频长续航模式」入口。'
    ],
    subDetails: [
      '原理：禁用后系统录屏入口与录制服务下线。\n\n代价：系统录屏不可用；第三方录屏 App 不受影响。',
      '原理：禁用后耳机返听链路停止，麦克风音频不再回传耳返。\n\n代价：K 歌/耳返类应用的实时监听失效；播放与通话不受影响。',
      '原理：禁用后媒体卡片与快捷控制不再生成。\n\n代价：通知栏与流体云的媒体卡片消失；播放本身不受影响。',
      '原理：禁用后解码加速与视频长续航模式下线，播放走常规解码路径。\n\n代价：视频长续航模式不可用；功耗与帧率影响未实测。'
    ],
    detail: '原理：禁用 screenrecorder、karaoke、mediacontroller、mediaturbo。\n\n启动链：screenrecorder 有 CommandRecorderProvider、MainActivity、RecorderRecoverySettingsService，是录屏入口与服务；karaoke 的 OppoKaraokeService 做耳返；mediacontroller 的 SlMediaService 与 SlMediaCardProvider（外加 seedling 的 FileShareProvider）驱动媒体卡片；mediaturbo 的 MediaTurboService、MediaTurboExtendService 提供解码加速，VideoEnduringModeActivity 是「视频长续航模式」。\n\n效果：录屏、耳返、媒体卡片、媒体加速与视频长续航全部下线。\n\n代价：系统录屏不可用（第三方录屏不受影响）；通知栏与流体云的媒体卡片、快捷播放控制消失；视频长续航模式不可用。解码加速缺失对功耗与帧率的影响未实测。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.screenrecorder" && echo disabled || echo enabled',
    verifyCmd: 'for p in com.oplus.screenrecorder com.coloros.karaoke com.oplus.mediacontroller com.oplus.mediaturbo; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done'
  },
  { key: 'disable_system_tools', icon: 'build--outlined', title: '系统工具和监控服务',
    desc: '关闭耗电/音频监控、日志与崩溃收集等 9 个后台组件',
    deps: '⚠️ 连带影响：日志工具(日志服务)被禁用后 logcat 输出受限，后续排查问题将缺乏日志依据；崩溃收集被禁用后，app 崩溃记录不会上报（对普通使用无感）；内容传送门（contentportal）被禁用后，「长按文本/图片拖拽到屏幕底部」的一拖直达/任意门功能失效，分享相关入口也可能受影响（社区反馈，未逐项实测）。',
    pkgs: ['com.oplus.powermonitor', 'com.oplus.audiomonitor', 'com.oplus.logkit', 'com.oplus.engineermode', 'com.oplus.crashbox', 'com.oplus.contentportal', 'com.oplus.postmanservice', 'com.oplus.subsys', 'com.oplus.engineernetwork'],
    subNames: ['电源监控', '音频监控', '日志工具', '工程模式', '崩溃收集', '内容传送门', '常规巡检', '子系统插件宿主', '工程网络'],
    subDescs: [
      '电源监控服务（powermonitor），按应用统计耗电并供设置页展示。',
      '音频监控服务（audiomonitor），监测音频通路状态与异常。',
      'ColorOS 日志工具（logkit），系统级日志抓取与落盘组件。',
      '工程模式应用（engineermode），产线/维修用的调试菜单入口。',
      '崩溃收集组件（crashbox），收集应用崩溃记录并上报。',
      '内容传送门（contentportal，/product/priv-app/ContentPortal，实测 APK 标签即「内容传送门」）：长按文本/图片拖拽到屏幕底部，按内容识别结果推荐可直达的应用与服务（设置 → 辅助功能 → 内容传送门）。',
      '远程诊断与自助维修（postmanservice）：DetectRepairService 做远程检测、RemoteLogCaptureActivity 远程抓日志、RemoteVerifyActivity 远程验机、StorageHealthInfoReceiver 报存储健康。',
      '子系统插件宿主（subsys），常驻进程，按 APK 路径加载 9 个网络感知与 QoE 插件（WifiQoe、NetworkSense、CellularQoe、BorderPreSearch、NetScore、NetPrediction、AppSense、MotionSense、CellMap），为演唱会、海岛等场景做定向网络增强。',
      '工程网络组件（engineernetwork），网络调试用的工程入口。'
    ],
    subDetails: [
      '原理：禁用后耗电统计采样停止，不再累计应用功耗数据。\n\n代价：设置里的电量统计/耗电排行不准或缺失；续航本身不受影响。',
      '原理：禁用后音频通路监测停止，不再后台轮询音频状态。\n\n代价：音频异常的后台监测缺失；实际播放不受影响。',
      '原理：禁用后 logkit 日志抓取停止，logcat 输出受限。\n\n代价：后续排查问题缺乏日志依据；日常使用无感（详见卡片警示）。',
      '原理：禁用后工程模式入口下线，不再响应拨号码唤起。\n\n代价：工程调试菜单不可用；普通用户无感。',
      '原理：禁用后崩溃记录收集与上报停止。\n\n代价：App 崩溃不再上报，厂商侧感知不到；对使用无感（详见卡片警示）。',
      '原理：禁用后内容传送门服务停止，拖拽内容不再触发门户与直达推荐。\n\n代价：「内容传送门」（一拖直达/拖拽直达/任意门）失效——长按文本/图片拖拽到屏幕底部不再弹出直达推荐，分享相关入口也可能受影响（社区反馈，未逐项实测）；常用 App 本身不受影响。',
      '原理：禁用后远程诊断、远程抓日志与远程验机通道停止。\n\n代价：客服远程排障与自助维修入口不可用；本机功能不受影响。',
      '原理：禁用该包只让它不再被显式拉起；实测（Ace5 / 2026-11）包处于禁用态时进程仍常驻运行（77 线程）、插件全部按路径映射进 /proc/<pid>/maps。宿主不查 PMS 状态。\n\n代价：基本无收益；子系统网络增强照常运行，通话与上网不受影响。',
      '原理：禁用后工程网络调试入口下线。\n\n代价：网络工程调试不可用；普通联网不受影响。'
    ],
    detail: '原理：禁用 9 个包：powermonitor、audiomonitor、logkit、engineermode、crashbox、contentportal、postmanservice、subsys、engineernetwork。\n\n启动链（实测）：powermonitor 有 BootCompletedRecevier 与 PowerMonitorDaemonService 常驻统计；audiomonitor 只暴露 ToggleProvider；logkit 抓日志；engineermode 的 EngineerModeOrderReceiver 响应拨号码、HceEmulationService 做卡模拟；crashbox 的 ThirdExceptionReportReceiver 收崩溃；contentportal 是「内容传送门」（ContentPortalService，长按文本/图片拖拽到屏幕底部触发跨应用直达推荐）；postmanservice 是远程诊断（DetectRepairService、RemoteLogCaptureActivity、RemoteVerifyActivity、StorageHealthInfoReceiver）；subsys 是插件宿主，按路径加载 9 个网络感知插件。\n\n效果：功耗与音频监控、日志抓取、工程入口、崩溃收集、内容传送门、远程诊断入口都停；subsys 禁用无效，进程照常运行。\n\n代价：电量统计与耗电排行不准；logcat 少一层（若同时开了「系统日志」则彻底没有）；崩溃不再上报厂商；客服远程抓日志与远程验机不可用；工程调试菜单不可用；内容传送门失效——长按文本/图片拖拽到屏幕底部的一拖直达/任意门不可用，分享相关入口也可能受影响（社区反馈，未逐项实测）。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.powermonitor" && echo disabled || echo enabled',
    verifyCmd: 'for p in com.oplus.powermonitor com.oplus.audiomonitor com.oplus.logkit com.oplus.engineermode com.oplus.crashbox com.oplus.contentportal com.oplus.postmanservice com.oplus.subsys com.oplus.engineernetwork; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done'
  },
  { key: 'disable_app_recover', icon: 'restore--outlined', title: '找回已卸载的系统应用',
    desc: '关闭应用商店里“找回已卸载应用”的后台服务',
    pkgs: ['com.oplus.apprecover'],
    subNames: ['找回已卸载的系统应用'],
    subGroup: '设置相关', subGroupIcon: 'settings--outlined', subGroupKey: 'disable_settings_related',
    detail: '原理：禁用 com.oplus.apprecover。\n\n启动链：它提供 AppRecoverActivity 与 CalendarMissActivity 两个入口页，以及 SpeechAssistAccessServiceProvider（供语音助手查询）。\n\n效果：应用商店里「找回已卸载应用」的后台与入口停。\n\n代价：不能再用这个入口找回误删的系统应用；手动安装或第三方商店不受影响。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.apprecover" && echo disabled || echo enabled',
    verifyCmd: 'if pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.apprecover"; then echo "com.oplus.apprecover:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:com.oplus.apprecover"; then echo "com.oplus.apprecover:missing"; else echo "com.oplus.apprecover:enabled"; fi'
  },
  { key: 'disable_notification_mgr', icon: 'notifications_off--outlined', title: '通知管理服务',
    desc: '关闭通知管理（流体云卡片与通知分类的后台宿主）',
    pkgs: ['com.oplus.notificationmanager'],
    subNames: ['通知与流体云'],
    subGroup: '设置相关', subGroupKey: "disable_settings_related",
    detail: '原理：禁用 com.oplus.notificationmanager。\n\n启动链（实测组件）：NotificationCenterService 与 NotificationStatusManagerService（都要求 oplus.permission.OPLUS_COMPONENT_SAFE）、OplusAssistService（要求 com.oppo.permission.safe.ASSISTANT）、FluidSeedingSettingSwitchProvider 与 MCS、渠道数据库 provider；进程 com.oplus.notificationmanager:ui 常驻。它就是系统里「流体云」（fluid seeding）的开关与卡片宿主，travelengine 的 queries 里也点名了它。\n\n效果：通知设置界面、通知渠道库、流体云开关与卡片宿主一并下线。\n\n代价：通知分类与渠道设置、角标与锁屏显示、特别提示灯、流体云卡片（含高德导航上岛）都会不可用。基础通知收发由 system_server 负责，仍能收到通知（UI 表现未实测）。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.notificationmanager" && echo disabled || echo enabled',
    verifyCmd: 'if pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.notificationmanager"; then echo "com.oplus.notificationmanager:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:com.oplus.notificationmanager"; then echo "com.oplus.notificationmanager:missing"; else echo "com.oplus.notificationmanager:enabled"; fi'
  },
  { key: 'disable_remote_control', icon: 'phonelink_erase--outlined', title: '远程控制服务',
    desc: '关闭远程协助与远程控制通道',
    pkgs: ['com.oplus.remotecontrol'],
    subNames: ['远程控制'],
    subGroup: '设置相关', subGroupKey: "disable_settings_related",
    detail: '原理：禁用 com.oplus.remotecontrol。\n\n启动链：RemoteControlCoreService 是控制通道本体，RemoteKeepForeService 负责保活，SyncContentProvider 同步设备与授权数据，配套 ConnectNewDeviceActivity 等连接面板。\n\n效果：远程协助与远程控制的连接、保活、数据同步全停。\n\n代价：客服远程协助与家人远程协助类功能不可用；本机其它功能不受影响。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.remotecontrol" && echo disabled || echo enabled',
    verifyCmd: 'if pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.remotecontrol"; then echo "com.oplus.remotecontrol:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:com.oplus.remotecontrol"; then echo "com.oplus.remotecontrol:missing"; else echo "com.oplus.remotecontrol:enabled"; fi'
  },
  { key: 'disable_travel_engine', icon: 'flight_takeoff--outlined', title: '出行引擎',
    desc: '关闭出行引擎（地图导航适配 + 智慧车载）',
    pkgs: ['com.oplus.travelengine'],
    subNames: ['出行引擎'],
    subGroup: '设置相关', subGroupKey: "disable_settings_related",
    detail: '原理：禁用出行引擎（travelengine）。它不是「行程卡片」本体，而是地图 App 与系统卡片 / 车机之间的适配层。\n\n启动链（实测）：导航开始 → travelengine 按内置映射表（AUTONAVI_MINIMAP=com.autonavi.minimap、BAIDU_MAP=com.baidu.BaiduMap、HUAXIAOZHU=com.huaxiaozhu.rider）解析导航状态 → 推给流体云本体（notificationmanager）与车机（ocar）。它声明的 queriesPackages 正是 sceneservice / notificationmanager / romupdate / 微信 / ocar；运行态无常驻服务，按需拉起，声明的无障碍服务当前未启用、不是主通道。\n\n效果：这条适配链断开。\n\n代价：导航中的高德地图不再上流体云（实测 2026-11-20，单项禁用即复现）；智慧车载「发送地址到车机屏导航」失效；高德 / 百度 / 花小猪 的导航类卡片消失。\n\n不受影响：航班 / 火车 / 外卖 / 快递 等「小布建议」卡片由 UMS 提供，与本项无关；场景服务（sceneservice）不随之停止。\n\n回滚：关闭本项后重启，或卸载模块即可恢复。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.travelengine" && echo disabled || echo enabled',
    verifyCmd: 'if pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.travelengine"; then echo "com.oplus.travelengine:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:com.oplus.travelengine"; then echo "com.oplus.travelengine:missing"; else echo "com.oplus.travelengine:enabled"; fi'
  },
  { key: 'disable_device_link', icon: 'link--outlined', title: '配件快连服务',
    desc: '关闭设备快连（Quick Connect）与碰一碰通道；⚠️ 会连带切断高德导航的流体云展示',
    pkgs: ['com.heytap.accessory'],
    subNames: ['配件快连'],
    subGroup: '设置相关', subGroupKey: "disable_settings_related",
    detail: '原理：禁用设备快连（heytap.accessory）。它是「设备快连 / Quick Connect」本体，同时是系统跨端框架里被多方绑定的服务提供方，不只是新配件配对弹窗。\n\n启动链（运行态实测）：开机自启常驻 InterconnectionPersistentService；CoreService（pantaconnect.CONNECTIVITY）被 com.oplus.linker 绑定，同时被 com.oplus.subsys、system、com.oplus.metis 持有；FrameworkService（FRAMEWORK_MANAGER）被 linker 与 com.android.phone 绑定；OplusAppServicesManagerClient 被 com.oplus.exsystemservice 绑定；OPDataMessageCallbackService 被 com.heytap.mcs 绑定。UMS 另把它注册为「设备快连」服务提供方（serviceId 268451912 / 268451913），NotificationCenter 的流体云资源也引用它。\n\n效果：上述绑定与注册全部失效。\n\n代价：NFC 碰一碰（贴一下传文件 / 碰平板键盘投屏 / 应用接力）不可用；附近设备发现与快连弹窗消失；查找设备（Findmy）不可用；高德导航不再在流体云显示（实测 2026-11-20 12:58，单项禁用即复现）；设备快连类流体云卡片消失。\n\n可能连带：linker / metis / subsys / phone / mcs 绑定失败后各自如何降级未逐个实测，跨屏互联、通话共享、推送回调可能出现异常。\n\n回滚：关闭本项后重启，或卸载模块即可恢复。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.heytap.accessory" && echo disabled || echo enabled',
    verifyCmd: 'if pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.heytap.accessory"; then echo "com.heytap.accessory:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:com.heytap.accessory"; then echo "com.heytap.accessory:missing"; else echo "com.heytap.accessory:enabled"; fi'
  },
  { key: 'disable_device_connect', icon: 'devices--outlined', title: '跨端互联服务',
    desc: '关闭跨屏互联（手机与电脑/平板协同）',
    pkgs: ['com.oplus.linker'],
    subNames: ['跨端互联'],
    subGroup: '设置相关', subGroupKey: "disable_settings_related",
    detail: '原理：禁用 com.oplus.linker（跨端互联）。\n\n启动链（实测）：DeviceManagerService 自启；SynergyCoreService 由 act=com.oplus.synergy.action.bind 绑定；SynergyTrustAgentService 被 system（uid 1000）绑定，是锁屏信任代理；DeepConnectCoreService 与 MacEngineService 负责深连与 Mac 侧引擎。它的 queries 覆盖 accessory、padconnect、cast、synergy、remotecontrol、pantanal.ums。\n\n效果：跨端互联的设备管理、协同、信任代理、深连全部停。\n\n代价：多屏协同、通知与剪贴板共享、手机解锁手表、平板与车机互联不可用；accessory 的 CoreService 少一个绑定方（两者互相依赖，先后禁用会互相影响，具体降级未实测）。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.linker" && echo disabled || echo enabled',
    verifyCmd: 'if pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.oplus.linker"; then echo "com.oplus.linker:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:com.oplus.linker"; then echo "com.oplus.linker:missing"; else echo "com.oplus.linker:enabled"; fi'
  },
  { key: 'disable_speedview', icon: 'auto_awesome--outlined', title: '速览（负一屏）支持组件',
    desc: '关闭速览（负一屏）及支持组件；⚠️ 会连带影响流体云展示',
    pkgs: ['com.coloros.ocs.opencapabilityservice', 'com.coloros.assistantscreen'],
    subNames: ['速览的支持组件', '速览/负一屏'],
    subDescs: [
      '速览组件开放服务（ocs.opencapabilityservice），为负一屏的第三方卡片提供数据接入通道。',
      '速览/负一屏本体（assistantscreen），左滑负一屏页面与其内容聚合；流体云声明依赖本包。'
    ],
    subDetails: [
      '原理：禁用后速览卡片的开放能力通道停止，卡片内容不再刷新。\n\n代价：负一屏卡片失效；左滑入口是否存在由下行 assistantscreen 决定。',
      '原理：禁用后负一屏页面下线，左滑不再进入负一屏。\n\n代价：左滑负一屏不可用或显示空白；流体云（colordirectservice）在 queriesPackages 里声明依赖本包，它的负一屏卡片与入口也会一并消失；桌面主屏不受影响。'
    ],
    subGroup: '屏幕服务', subGroupKey: "disable_screen_services",
    detail: '原理：禁用 ocs.opencapabilityservice 与 coloros.assistantscreen。\n\n启动链：opencapability 的 ColorOcsService 是开放能力通道，被 karaoke、mediaturbo、cosa、carlink、cast、aiunit、deepthinker 等一批包 queries；assistantscreen 自带 FileProvider 与 WorkManager 任务，queries 里点名 metis、sceneservice、pantanal.ums、高德与百度地图、ocar、smartdrive、日历，是负一屏聚合页本体。\n\n效果：负一屏页面与卡片数据通道停。\n\n代价：左滑负一屏不可用；流体云在负一屏的卡片与入口消失（colordirect 的 queriesPackages 声明依赖 assistantscreen）；桌面主屏与其它应用不受影响。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.coloros.ocs.opencapabilityservice" && echo disabled || echo enabled',
    verifyCmd: 'for p in com.coloros.ocs.opencapabilityservice com.coloros.assistantscreen; do if pm list packages -d --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:$p"; then echo "$p:missing"; else echo "$p:enabled"; fi; done'
  },
  // 【v2.3.17 需求4】全局搜索 / 挂在 屏幕服务 一级下（subGroupKey 与本组其余项同源，
  // 保证一级聚合能直接看到它）。单包项，规范同 PKG_TABLE 单包行。
  { key: 'disable_quick_search', icon: 'search--outlined', title: '全局搜索',
    desc: '关闭全局搜索（桌面下拉/全局检索）',
    pkgs: ['com.heytap.quicksearchbox'],
    subNames: ['全局搜索'],
    subGroup: '屏幕服务', subGroupIcon: "smartphone--outlined", subGroupKey: "disable_screen_services",
    detail: '原理：禁用 com.heytap.quicksearchbox。\n\n启动链：BootCompletedReceiver 开机拉起 KeepAliveService 常驻保活，GlobalSearchProvider 是对外提供搜索结果的出口，MultiSearchHomeActivity 是搜索主页。\n\n效果：桌面下拉全局搜索与检索服务停。\n\n代价：全局搜索入口不可用；桌面与其它应用不受影响。\n\n回滚：关闭本项后重启，或卸载模块（按归属基线还原）。',
    checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.heytap.quicksearchbox" && echo disabled || echo enabled',
    verifyCmd: 'if pm list packages -d --user 0 2>/dev/null | grep -qF "package:com.heytap.quicksearchbox"; then echo "com.heytap.quicksearchbox:disabled"; elif ! pm list packages --user 0 2>/dev/null | grep -qF "package:com.heytap.quicksearchbox"; then echo "com.heytap.quicksearchbox:missing"; else echo "com.heytap.quicksearchbox:enabled"; fi'
  }
]}
];
