#!/system/bin/sh
# ================================================================
# ColorOS 优化模块 - post-fs-data 阶段脚本
# 执行时机：data 分区挂载后、系统服务启动前
# ================================================================

MODDIR=${0%/*}

# 公共库：CONFIG / WORK_DIR / PROP_PREFIX（含旧版遗留属性前缀，仅用于 v1.x→v2.0 配置迁移读取）+
#   log / is_on / is_late_load_root / detect_late_load_root（单一来源）
# 【C 改造】时间戳改用开机秒数：本阶段系统时钟尚未同步，date 返回接近 epoch 的值
#   （实测日志首行 = 1971-05-28 05:00:16），导致 1971/2026 乱序混排，
#   按时间排序定位故障会得出错误结论。/proc/uptime 单调递增，永远可靠。
#   故本脚本设 LOG_TS_MODE=uptime（lib/common.sh 的 log 据此切换格式）。
. "$MODDIR/lib/common.sh"

LOG_FILE="$WORK_DIR/post-fs-data.log"
LOG_TS_MODE="uptime"
mkdir -p "$WORK_DIR"

# ===================== 软重启重放保护（v2.3.38 · 2026-12-26 事故修复） =====================
# 【背景】KernelSU 管理器的「软重启」（上游 userspace/ksud/src/soft_reboot.rs）不重启内核：
#   stop → 在【运行中的系统】上重跑每个模块的 post-fs-data.sh（on_post_fs_data）→ start。
#   2026-12-26 实测事故：当时 / 是 shared:1、挂载表 115 条 shared 挂载，本脚本无条件再跑
#   13+ 次 mount -o bind/tmpfs → busybox mount 卡在 attach_recursive_mnt 50~84s（两次 RCU
#   stall）→ init/property 服务阻塞 → system_server 被 watchdog 连续杀死、整机失联；
#   bootloop 计数还被重放推高到 4 → 模块自写 disable 把自己停了。
# 【判据】/proc/sys/kernel/random/boot_id 由内核在真开机时生成，软重启不动内核 → 值不变。
#   与上次记录相等 = 软重启重放（或同一 boot 内的二次调用）→ 直接退出：
#     · 不做任何 mount（stop/start 不会清掉已有挂载层，跳过不损失功能）；
#     · 不增 bootloop 计数（否则正常软重启也会被误判成 bootloop）；
#     · 不清空 LOG_FILE（保留冷启动那一轮的现场日志，软重启证据可查）。
# 【诚实边界】"软重启后 boot_id 不变"由内核机制推断，尚未在真机软重启实测（v2.3.38 待测）；
#   boot_id 读不到（proc 异常）时退回原行为照常执行，不 fail-close。
BOOT_ID_FILE="$WORK_DIR/.last_boot_id"
CUR_BOOT_ID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '[:space:]')
if [ -n "$CUR_BOOT_ID" ] && [ -f "$BOOT_ID_FILE" ] && [ "$(cat "$BOOT_ID_FILE" 2>/dev/null)" = "$CUR_BOOT_ID" ]; then
    log "[SoftReboot] ⏭️ boot_id 未变（$CUR_BOOT_ID）= 软重启重放/同 boot 二次调用，跳过挂载与 bootloop 计数"
    exit 0
fi

# ===================== 并发保护（同一 boot 只允许一个实例做挂载） =====================
# 软重启被连点时会同时跑起多个实例（2026-12-26 实测同秒出现计数 3 与 4 两份日志）→
# 并发 mount 会相互叠加挂载传播。用原子 mkdir 当锁；锁内 boot_id 与当前不同 = 上次开机
# 实例被强杀留下的过期锁（ksud 共享 deadline 超时会杀脚本），直接清掉复用。
LOCK_DIR="$WORK_DIR/.post-fs-data.lock"
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    _lk_id=$(cat "$LOCK_DIR/boot_id" 2>/dev/null | tr -d '[:space:]')
    if [ -n "$CUR_BOOT_ID" ] && [ "$_lk_id" = "$CUR_BOOT_ID" ]; then
        log "[Lock] ⏭️ 同一 boot 已有 post-fs-data.sh 实例在运行，跳过"
        exit 0
    fi
    rm -rf "$LOCK_DIR" 2>/dev/null
    if ! mkdir "$LOCK_DIR" 2>/dev/null; then
        log "[Lock] ⚠️ 无法获取锁目录，跳过本次执行"
        exit 0
    fi
fi
printf '%s\n' "$CUR_BOOT_ID" > "$LOCK_DIR/boot_id" 2>/dev/null
# 退出（含 exit 0 与异常结束）都要释放锁；用信号 0 而非 EXIT，兼容 mksh/dash/bash
trap 'rm -rf "$LOCK_DIR" 2>/dev/null' 0

: > "$LOG_FILE"
log "========== post-fs-data.sh 开始执行 =========="
if [ -n "$CUR_BOOT_ID" ]; then
    printf '%s\n' "$CUR_BOOT_ID" > "$BOOT_ID_FILE" 2>/dev/null
fi

# ===================== 临时 root（late-load）判定 =====================
# 判定函数统一在 lib/common.sh（同 service.sh；late-load 真机未实测）。
# 临时 root 冷重启后模块不运行 → persist 属性等持久写入无法自动回滚，必须跳过；
# bind / tmpfs 等瞬态覆盖重启自然失效，保留。
detect_late_load_root
if [ "$LATE_LOAD_ROOT" = "1" ]; then
    log "[环境] 检测到临时 root（late-load）：跳过持久化项（oiface 属性），保留 bind / tmpfs 等瞬态覆盖"
fi

# ===================== Bootloop 保护 =====================
# 原理：每次开机 post-fs-data.sh 执行时计数器+1；
#       boot-completed.sh 在系统成功启动后将计数器归零；
#       若连续3次开机计数器未被归零（bootloop）→ 自动禁用模块。
BOOT_COUNT_FILE="/data/adb/coloros_optimize_boot_count"
BOOTLOOP_FLAG="/data/adb/coloros_optimize_bootloop_flag"
CURRENT_COUNT=$(cat "$BOOT_COUNT_FILE" 2>/dev/null || echo 0)
# 【v2.3.39 修复「重新启用后又被自动禁用」】bootloop_flag 只在计数≥3 自动禁用时生成；
#   模块一旦被自动禁用，KSU 不再执行本脚本 → 没人清计数与 flag。用户从管理器把开关拨回
#   （删掉 disable）再开机时，计数仍 ≥3 → 立刻又被 touch disable 停掉，表现就是
#   "模块无法开启"。脚本能跑到这里 ⇒ disable 不存在 ⇒ 用户已手动重新启用 →
#   视为人工放行：计数清零、清 flag，本轮从 1 重新计。
#   （2026-12-26 实测：计卡在 4 / flag=4，重装+重启仍被自己禁用。）
if [ -f "$BOOTLOOP_FLAG" ]; then
    log "[Bootloop] 检测到上次自动禁用留下的标记（用户已手动重新启用）→ 计数清零重来"
    CURRENT_COUNT=0
    rm -f "$BOOTLOOP_FLAG" 2>/dev/null
fi
CURRENT_COUNT=$((CURRENT_COUNT + 1))
echo "$CURRENT_COUNT" > "$BOOT_COUNT_FILE"
log "[Bootloop] 开机计数: $CURRENT_COUNT"
if [ "$CURRENT_COUNT" -ge 3 ]; then
    log "[Bootloop] ⚠️ 连续 $CURRENT_COUNT 次未完成启动，自动禁用模块！"
    touch "$MODDIR/disable"
    echo "$CURRENT_COUNT" > "$BOOTLOOP_FLAG"
    # 紧急恢复：卸载所有 bind mount
    # 【修复】原列表只覆盖 /system/bin，漏了 /system/xbin、漏了 OTA 目录，
    #         且必然会漏掉后续新增的挂载目标 → 补全并追加新目标
    for bin in logd logcat logpersist.start logpersist.stop logtagd update_engine update_engine_client; do
        umount "/system/bin/$bin" 2>/dev/null
        umount "/system/xbin/$bin" 2>/dev/null
    done
    # 【v2.3.8】紧急恢复范围补全：数据回传二进制的 bind 也必须卸掉，
    #   否则 bootloop 自动禁用模块后，挂载仍留在原地 → 表现为"模块没生效也没恢复"。
    #   清单 = 现行 6 个 + mediametrics（v2.3.10 起不再禁用，但若设备还挂着旧版本
    #   留下的 bind，这里必须兜底卸掉，否则 Oboe/AAudio 应用会持续无声+ANR）。
    for dc in /system_ext/bin/midasd /system_ext/bin/ostatsd /system_ext/bin/ostats_pullerd \
              /system_ext/bin/ostats_tpd /system_ext/bin/criticallog \
              /vendor/bin/subsystem_ramdump /system/bin/mediametrics; do
        umount "$dc" 2>/dev/null
    done
    for apk_dir in /system/app/OTA /system/priv-app/OTA /system/app/OplusOTA /system/priv-app/OplusOTA; do
        umount "$apk_dir" 2>/dev/null
    done
    umount /odm/etc/wifi/cnss_diag.conf 2>/dev/null
    umount /odm/etc/wifi/cnss_diag_always_on.conf 2>/dev/null
    umount /mnt/vendor/persist/wlan/cnss_diag.conf 2>/dev/null
    umount /mnt/vendor/persist/wlan/cnss_diag_always_on.conf 2>/dev/null
    umount /data/vendor/wifi/logs 2>/dev/null
    umount /data/vendor/wifi/wlan_logs 2>/dev/null
    umount /data/vendor/wifi/buffered_wlan_logs 2>/dev/null
    umount /data/vendor/wifi/cnss_diag.conf 2>/dev/null
    umount /data/misc/bluetooth/logs 2>/dev/null
    log "[Bootloop] 已创建 disable 文件，下次重启模块将被禁用；本轮不再继续挂载（退出）"
    # 【v2.3.38】必须退出：原先继续往下会重新 mount 一遍，2026-12-26 事故里同秒两个实例
    #   一边 umount 一边 remount，把挂载传播卡死与计数误判叠在一起。已禁用模块不该再挂载。
    exit 0
fi

# 创建 dummy 文件（用于 mount bind 覆盖二进制）
DUMMY="$WORK_DIR/dummy"
if [ ! -f "$DUMMY" ]; then
    touch "$DUMMY"
    chmod 755 "$DUMMY"
    log "创建 dummy 文件"
fi

# ===================== SELinux 规则注入 =====================
# 【关键修复】允许 late_start service 执行 pm disable-user（pm uninstall
# 已按 coloros.md P0 铁律从模块移除——卸载类命令会致 ColorOS bootloop）
# 注意：正确做法是使用模块自带的 sepolicy.rule 文件（KernelSU 在
#       post-fs-data 阶段自动加载，无需手动调用 ksud sepolicy）。
#       KernelSU v3.2.4 的 ksud sepolicy 子命令没有 --live 参数！
#       （CLI 只有 Patch/Apply/Check，Patch 即实时生效）
#       旧版此处写 "ksud sepolicy --live ..." 会导致参数解析失败，
#       所有规则静默注入失败 → service.sh 中 pm 全部报 "Can't find service: package"
log "[SELinux] 规则由模块 sepolicy.rule 自动注入（KernelSU 官方机制）"

# 验证 ksud 存在（仅记录，不再手动注入）
if [ -f "/data/adb/ksu/bin/ksud" ]; then
    log "[SELinux] 检测到 ksud，sepolicy.rule 将由 ksud 在 post-fs-data 自动加载"
elif [ -f "/data/adb/ksu/ksud" ]; then
    log "[SELinux] 检测到 ksud(备用路径)，sepolicy.rule 将由 ksud 在 post-fs-data 自动加载"
else
    log "[SELinux] 未找到 ksud，请确认 KernelSU 安装正常"
fi

# ===================== Logd 禁用 =====================
# 【v2.0】配置读取 is_on 统一在 lib/common.sh：优先 config.json，缺文件时旧属性作为升级迁移 fallback
if is_on "disable_logd"; then
    log "[Logd] 开始 mount 覆盖..."
    for bin in logd logcat logpersist.start logpersist.stop logtagd; do
        TARGET="/system/bin/$bin"
        if [ -f "$TARGET" ]; then
            mount -o bind "$DUMMY" "$TARGET" 2>/dev/null
            if [ $? -eq 0 ]; then
                log "  ✅ 覆盖成功: $TARGET"
            else
                log "  ❌ 覆盖失败: $TARGET"
            fi
        fi
    done
    for bin in logd logcat; do
        TARGET="/system/xbin/$bin"
        if [ -f "$TARGET" ]; then
            mount -o bind "$DUMMY" "$TARGET" 2>/dev/null
            log "  覆盖 xbin: $TARGET"
        fi
    done
    # 【v2.3.20 审计】不再写 logd.logpersistd / logd.logpersistd.enable /
    #   persist.logd.disabled —— 临时 umount 后 grep 真实 logd(766224B) 与 lib64、
    #   全部 init rc 均 0 命中，属空转属性。禁用效果只依赖上面的 bind 覆盖。
    log "[Logd] mount 覆盖完成"
else
    log "[Logd] 未启用，跳过"
fi

# ===================== 云控域名阻断（hosts 合并覆盖） =====================
# 【为什么在模块内做】社区用户多数没装 bindhosts，域名拦截不能依赖外部模块。
# 【做法】cloud_hosts.sh 读当前生效的 hosts（可能已被其它 hosts 模块挂载）→
#         剥掉本模块旧标记段 → 追加云控域名 → bind 覆盖 /system/etc/hosts。
# 【警告】被拦域名解析到 0.0.0.0：场景卡片（出行/快递/日程）与短信推广可能不再刷新；
#         不影响通话/短信/网络/账号等核心功能。
# 【回滚】WebUI 关闭对应开关后重启，或卸载模块（uninstall.sh 会卸载挂载层）。
MODDIR=${0%/*}
if [ -f "$MODDIR/cloud_hosts.sh" ]; then
    . "$MODDIR/cloud_hosts.sh"
    cloud_hosts_apply
else
    log "[CloudHosts] ⚠️ 未找到 cloud_hosts.sh，跳过域名阻断"
fi

# ===================== OTA 阻断 =====================
if is_on "block_ota"; then
    log "[OTA] 开始 mount 覆盖..."
    for bin in update_engine update_engine_client; do
        TARGET="/system/bin/$bin"
        if [ -f "$TARGET" ]; then
            mount -o bind "$DUMMY" "$TARGET" 2>/dev/null
            if [ $? -eq 0 ]; then
                log "  ✅ 覆盖成功: $TARGET"
            else
                log "  ❌ 覆盖失败: $TARGET"
            fi
        fi
    done
    for apk_dir in /system/app/OTA /system/priv-app/OTA /system/app/OplusOTA /system/priv-app/OplusOTA; do
        if [ -d "$apk_dir" ]; then
            mount -o bind "$DUMMY" "$apk_dir" 2>/dev/null
            log "  覆盖 OTA 目录: $apk_dir"
        fi
    done
    rm -rf /data/data/com.oplus.ota/cache/* 2>/dev/null
    rm -rf /data/data/com.coloros.ota/cache/* 2>/dev/null
    rm -rf /data/ota_package/* 2>/dev/null
    # 【v2.3.20 审计】不再写 persist.sys.ota.disabled / persist.ota.auto_download
    #   （全机 0 读取方）；拦更新只靠禁包 + 停引擎 + bind 覆盖。
    log "[OTA] 覆盖完成"
else
    log "[OTA] 未启用，跳过"
fi

# ===================== WiFi 日志关闭（纯 bind-mount，零 pm/pkill） =====================
# 【原因】cnss_diag 按 LOG_PATH_FLAG 决定是否写日志，写入目录为
#        /data/vendor/wifi/logs/（实测当前为空），单次触发约 6×70MB。
# 【真实数据流】wifiserver(/odm/bin/init.oplus.wifi.sh L22) 每次开机把
#        /odm/etc/wifi/cnss_diag.conf  cp 到 /mnt/vendor/persist/wlan/ 同名文件，
#        两份实测 md5 完全一致 → 两个路径都是候选配置源。
# 【警告】bind 挂载后 SELinux 检查的是【源文件】上下文，必须 chcon 对齐
#        （/odm 用 vendor_configs_file，persist 用 mnt_vendor_file，均为实测值），
#        否则读方进程会被 AVC 拒 → 静默失效。
# 【回滚】uninstall.sh 与下方 else 分支均执行 umount，恢复原始 conf。
#
# ===== 首次刷入实测修正（v2.3.7）=====
# 【原假设错误】原先以为时序是 post-fs-data → on boot → class_start core → wifiserver。
# 【实测】KernelSU 在本机执行 post-fs-data.sh 是【开机 +71 秒】，
#         而 wifiserver(class core, oneshot) 在【开机 +10 秒】就已经
#         执行完 cp（/odm/bin/init.oplus.wifi.sh L22: cp /odm/... → persist/）。
#         → 我们的 bind 晚了 61 秒，cp 读到的仍是原始 /odm（=1），
#           实测 persist 副本 = LOG_PATH_FLAG = 1（挂载数=2 但副本没变）。
# 【对策】同时覆盖【/odm 源】与【persist 副本】两条路径，
#         无论 cnss_diag 读哪个都拿到 0。
# 【关键】bind 后路径的 SELinux 上下文跟【源文件】走：
#           /odm 路径        → vendor_configs_file（实测原值）
#           persist 路径     → mnt_vendor_file（实测原值）
#         同一 inode 只能有一个上下文 → 必须为 persist 单独生成一份副本再 chcon。
WIFI_CONF_A="/odm/etc/wifi/cnss_diag.conf"
WIFI_CONF_B="/odm/etc/wifi/cnss_diag_always_on.conf"
WIFI_PERSIST_A="/mnt/vendor/persist/wlan/cnss_diag.conf"
WIFI_PERSIST_B="/mnt/vendor/persist/wlan/cnss_diag_always_on.conf"
if is_on "disable_wifi_log"; then
    SRC_A="$MODDIR/cnss_diag_off.conf"
    SRC_B="$MODDIR/cnss_diag_always_on_off.conf"
    if [ ! -f "$SRC_A" ] || [ ! -f "$SRC_B" ]; then
        log "[WiFiLog] ❌ 模块内缺 conf 文件，跳过（$SRC_A / $SRC_B）"
    else
        # --- 路径 1：覆盖 /odm 源（对未来任何重新 cp 生效）---
        chcon u:object_r:vendor_configs_file:s0 "$SRC_A" "$SRC_B" 2>/dev/null
        if [ -f "$WIFI_CONF_A" ]; then
            if mount -o bind "$SRC_A" "$WIFI_CONF_A" 2>/dev/null; then
                log "  ✅ WiFi日志关闭(/odm): $WIFI_CONF_A"
            else
                log "  ❌ WiFi bind 失败: $WIFI_CONF_A"
            fi
        fi
        if [ -f "$WIFI_CONF_B" ]; then
            if mount -o bind "$SRC_B" "$WIFI_CONF_B" 2>/dev/null; then
                log "  ✅ WiFi日志关闭(/odm): $WIFI_CONF_B"
            else
                log "  ❌ WiFi bind 失败: $WIFI_CONF_B"
            fi
        fi

        # --- 路径 2：覆盖 persist 副本（cnss_diag 实际读取的那份）---
        # wifiserver 已在 +10s cp 完成，这里把结果再盖成 0。
        # 副本单独放 WORK_DIR 以便与 /odm 用的源区分 inode（不同 SELinux 上下文）。
        SRC_P_A="$WORK_DIR/cnss_diag.persist.conf"
        SRC_P_B="$WORK_DIR/cnss_diag_always_on.persist.conf"
        if cp -f "$SRC_A" "$SRC_P_A" 2>/dev/null && cp -f "$SRC_B" "$SRC_P_B" 2>/dev/null; then
            chcon u:object_r:mnt_vendor_file:s0 "$SRC_P_A" "$SRC_P_B" 2>/dev/null
            if [ -f "$WIFI_PERSIST_A" ]; then
                if mount -o bind "$SRC_P_A" "$WIFI_PERSIST_A" 2>/dev/null; then
                    log "  ✅ WiFi日志关闭(persist): $WIFI_PERSIST_A"
                else
                    log "  ❌ persist bind 失败: $WIFI_PERSIST_A"
                fi
            else
                log "  ⚠️ persist 副本不存在，跳过: $WIFI_PERSIST_A"
            fi
            if [ -f "$WIFI_PERSIST_B" ]; then
                if mount -o bind "$SRC_P_B" "$WIFI_PERSIST_B" 2>/dev/null; then
                    log "  ✅ WiFi日志关闭(persist): $WIFI_PERSIST_B"
                else
                    log "  ❌ persist bind 失败: $WIFI_PERSIST_B"
                fi
            else
                log "  ⚠️ persist 副本不存在，跳过: $WIFI_PERSIST_B"
            fi
        else
            log "  ❌ 生成 persist 副本失败，persist 路径未覆盖"
        fi

        # --- 路径 3：二进制内硬编码的 fallback 出口（纵深防御）---
        # strings /vendor/bin/cnss_diag 挖出三个备选出口：
        #   /data/vendor/wifi/cnss_diag.conf      ← -m 文件缺失时的备选配置
        #   /data/vendor/wifi/wlan_logs/          ← 硬编码默认 LOG_STORAGE_PATH
        #   /data/vendor/wifi/buffered_wlan_logs/ ← conf 内 HOST/FIRMWARE_LOG_FILE
        # 【为什么还要这层】路径 1/2 只在"配置被正确读取"时有效。
        #   若 -m 指向的 persist 文件意外缺失，cnss_diag 会回落到上面三处。
        #   这一层【不依赖配置】，纯目录级封堵 → 纵深防御。
        # 【已知放弃】/mnt/media_rw/sdcard1/wlan_logs/ 是"配置完全缺失"时的
        #   最后 fallback，挂在 FUSE/sdcard 上，overlay 风险大于收益。
        # 3a) fallback 配置：系统本无此文件，缺失则写入 LOG_PATH_FLAG=0 版本
        WIFI_FB_CONF="/data/vendor/wifi/cnss_diag.conf"
        WIFI_FB_MARKER="$WORK_DIR/.wifi_fb_conf_created"
        if [ -f "$WIFI_FB_CONF" ]; then
            if grep -qE '^LOG_PATH_FLAG[[:space:]]*=[[:space:]]*0' "$WIFI_FB_CONF" 2>/dev/null; then
                log "  ✅ fallback 配置已是 0: $WIFI_FB_CONF"
            elif mount -o bind "$SRC_A" "$WIFI_FB_CONF" 2>/dev/null; then
                log "  ✅ fallback 配置已 bind 覆盖为 0: $WIFI_FB_CONF"
            else
                log "  ⚠️ fallback 配置覆盖失败: $WIFI_FB_CONF"
            fi
        else
            if cp "$SRC_A" "$WIFI_FB_CONF" 2>/dev/null; then
                # 属主对齐父目录 /data/vendor/wifi(1010) 与运行者 cnss_diag(uid 1000, system)
                chown 1000:1010 "$WIFI_FB_CONF" 2>/dev/null
                chmod 666 "$WIFI_FB_CONF" 2>/dev/null
                touch "$WIFI_FB_MARKER" 2>/dev/null
                log "  ✅ fallback 配置已创建(LOG_PATH_FLAG=0): $WIFI_FB_CONF"
            else
                log "  ⚠️ fallback 配置创建失败: $WIFI_FB_CONF"
            fi
        fi

        # 3b) 三个写入目录 → tmpfs（写入成功不报错，但零落盘、重启即清）
        # 属主/上下文均按实测 file_contexts 对齐：
        #   /data/vendor/wifi/logs      = 770 1000:1000, vendor_wifi_vendor_data_file
        #   /data/vendor/wifi/wlan_logs = 专属类型 vendor_wifi_vendor_log_data_file
        for entry in \
            "/data/vendor/wifi/logs:vendor_wifi_vendor_data_file" \
            "/data/vendor/wifi/wlan_logs:vendor_wifi_vendor_log_data_file" \
            "/data/vendor/wifi/buffered_wlan_logs:vendor_wifi_vendor_data_file"; do
            _dir="${entry%%:*}"
            _ctx="${entry##*:}"
            # 【回收凭证】只记录【本模块亲手创建】的目录。
            #   原生就存在的（如 /data/vendor/wifi/logs）永不记录 → 永不被回收。
            #   [ ! -d ] 守卫天然去重：创建后下次开机不再追加。
            if [ ! -d "$_dir" ]; then
                mkdir -p "$_dir" 2>/dev/null
                echo "$_dir" >> "$WORK_DIR/.wifi_dirs_created" 2>/dev/null
            fi
            # 先给【底层真实目录】设好属主与上下文：umount 后它会重新露出
            chown 1000:1010 "$_dir" 2>/dev/null
            chmod 770 "$_dir" 2>/dev/null
            chcon "u:object_r:${_ctx}:s0" "$_dir" 2>/dev/null
            if mount -t tmpfs -o "size=64m,uid=1000,gid=1000,mode=770" tmpfs "$_dir" 2>/dev/null; then
                # tmpfs 新根 inode 上下文也会被重置，需再对齐一次
                chcon "u:object_r:${_ctx}:s0" "$_dir" 2>/dev/null
                log "  ✅ 写入目录已 tmpfs 化: $_dir"
            else
                log "  ⚠️ tmpfs 挂载失败: $_dir"
            fi
        done
    fi
else
    umount "$WIFI_CONF_A" 2>/dev/null
    umount "$WIFI_CONF_B" 2>/dev/null
    umount "$WIFI_PERSIST_A" 2>/dev/null
    umount "$WIFI_PERSIST_B" 2>/dev/null
    umount /data/vendor/wifi/logs 2>/dev/null
    umount /data/vendor/wifi/wlan_logs 2>/dev/null
    umount /data/vendor/wifi/buffered_wlan_logs 2>/dev/null
    umount /data/vendor/wifi/cnss_diag.conf 2>/dev/null
    # 【警告】只删除【本模块创建】的 fallback 配置，绝不误删系统原生文件
    if [ -f "$WORK_DIR/.wifi_fb_conf_created" ]; then
        rm -f /data/vendor/wifi/cnss_diag.conf 2>/dev/null
        rm -f "$WORK_DIR/.wifi_fb_conf_created" 2>/dev/null
        log "[WiFiLog] 已移除本模块创建的 fallback 配置"
    fi
    # 【警告】回收本模块创建的写入目录。用 rmdir 而非 rm -rf：
    #   非空说明系统已在使用，一律保留不删。
    if [ -f "$WORK_DIR/.wifi_dirs_created" ]; then
        while IFS= read -r _d; do
            [ -n "$_d" ] && rmdir "$_d" 2>/dev/null
        done < "$WORK_DIR/.wifi_dirs_created"
        rm -f "$WORK_DIR/.wifi_dirs_created" 2>/dev/null
        log "[WiFiLog] 已回收本模块创建的写入目录（仅空目录）"
    else
        # 【兼容 ≤v2.3.6】那两个目录由旧版创建，当时还没有 marker 机制。
        # 只回退这两个实测确认模块新建的路径；/data/vendor/wifi/logs 是系统原生目录，
        # 任何情况下都不碰。仍只用 rmdir（空才删），非空即保留。
        rmdir /data/vendor/wifi/wlan_logs 2>/dev/null
        rmdir /data/vendor/wifi/buffered_wlan_logs 2>/dev/null
        log "[WiFiLog] 已回收兼容目录（仅空目录）"
    fi
    log "[WiFiLog] 未启用，跳过"
fi

# ===================== 蓝牙日志关闭（tmpfs overlay，零 pm/pkill） =====================
# 【原因】com.android.bluetooth 持续写 /data/misc/bluetooth/logs/，
#        实测 50MB / 3 文件（封顶 10 文件 ≈141MB），≈16MB/h，持续增长。
#        属性开关全空或无效（实测 persist.sys.oplus.bt.log_off_bt=true 仍写；
#        bluetoothlog_manager.sh 是空壳 stub）。
#        → 用 tmpfs overlay：BT stack 写入成功不报错，但零落盘、重启即消失。
# 【不删已有日志】磁盘上原有文件保留，仅被 tmpfs 遮蔽；
#        卸载模块 umount 后原文件自然恢复可见。
# 【警告】tmpfs 挂载后新根 inode 默认 root:root 0755，bluetooth 进程进不去
#        → 必须在 mount 参数里直接指定 uid/gid/mode（实测 bluetooth = 1002:1002，
#        原目录 stat = 770 1002:1002）。
# 【警告】挂载后必须对齐 SELinux 上下文。实测真实类型是
#        u:object_r:bluetooth_logs_data_file:s0（【带 _logs】，
#        不是 bluetooth_data_file），用错类型 bluetooth 域写入会被 AVC 拒。
# 【回滚】uninstall.sh 与下方 else 分支均执行 umount。
BTLOG="/data/misc/bluetooth/logs"
if is_on "disable_bluetooth_log"; then
    mkdir -p "$BTLOG" 2>/dev/null
    if mount -t tmpfs -o "size=128m,uid=1002,gid=1002,mode=770" tmpfs "$BTLOG" 2>/dev/null; then
        chcon -R u:object_r:bluetooth_logs_data_file:s0 "$BTLOG" 2>/dev/null
        log "  ✅ 蓝牙日志已 overlay 为 tmpfs: $BTLOG"
    else
        log "  ❌ tmpfs 挂载失败: $BTLOG"
    fi
else
    umount "$BTLOG" 2>/dev/null
    log "[BtLog] 未启用，跳过"
fi

# ===================== 数据回传与采集守护关闭（bind 空文件，B 方案） =====================
# 【覆盖范围】v2.3.8 新增；v2.3.10 移除 mediametrics 后一次覆盖 6 个常驻采集进程：
#   midasd / ostatsd / ostats_pullerd / ostats_tpd
#       → ColorOS「实验室模式」数据采集链
#         （/system_ext/etc/init/midasd.rc、ostatsd.rc、ostats_pullerd.rc、ostats_tpd.rc）
#         实测 4 个进程全部 ppid=1 常驻，rc 中均为 disabled，
#         由 on property:sys.boot_completed=1 && persist.sys.*.enable=1 拉起。
#   criticallog          → ColorOS 关键日志守护（debuglog_common.rc:48, class main）
#   subsystem_ramdump    → 真实服务名 vendor.ss_ramdump（init.qcom.rc:491, class main, disabled）
#                          路径用 /vendor/bin（/system/vendor 是指向 /vendor 的软链）
#
# 【v2.3.10 移除 mediametrics】原清单第 7 个是 /system/bin/mediametrics（AOSP 媒体指标，
#   /system/etc/init/mediametrics.rc, class main）。它【不是】ColorOS 数据采集组件，
#   而是 AOSP 框架自带的 media.metrics 服务实现，禁用会造成实测故障：
#     证据 /data/anr/anr_29538_2026-09-27-02-26-14-440（节拍器 de.moekadu.metronomenext）主线程栈：
#       #02 libbinder.so        android::CppBackendShim::getService   ← 阻塞重试(usleep 循环)
#       #03 libmediametrics.so  android::mediametrics::BaseItem::submitBuffer
#       #05 libaaudio_internal.so aaudio::AudioStreamTrack::open      ← 音频流打不开
#       #08 oboe::AudioStreamAAudio::open                             ← 应用走 Oboe/AAudio
#   即：用 Oboe/AAudio 的应用（节拍器类低延迟应用）在建流时会同步 submitBuffer 到
#   media.metrics，服务不存在 → 主线程无限阻塞 → 无声 + 5 秒后 Input dispatching ANR。
#   用普通 MediaPlayer / Java AudioTrack 的应用不走这条路径，故只有「节拍器这类」中招。
#   → 从 DC_BINS 移除，恢复 6 个。
#
# 【为什么不会变砖】已全量扫描 /system*/etc/init 与 /vendor/etc/init：
#   上述 6 个服务【均未标记 critical】（critical 只出现在 hwservicemanager /
#   zygote / keystore2 / lmkd / servicemanager / init.rc:2412）。
#   Android init 对【非 critical】服务 exec 失败只做指数退避重试，不触发 reboot
#   → 无 bootloop 风险。本模块现有 logd / update_engine 即同款 bind 空文件，
#     已稳定复刷多轮，属实证过的手段。
#
# 【时序】midasd/ostats* 是 disabled + boot_completed 后属性拉起 → 本阶段 bind
#   一定先到位，不会与 init 抢启动；criticallog 是 class main，
#   可能已在运行 → 由 service.sh 第 9 节补杀（bind 只挡未来 exec，挡不住在跑进程）。
#
# 【回滚】uninstall.sh 与下方 else 分支均执行 umount，原始二进制重新可见。
DC_BINS="/system_ext/bin/midasd /system_ext/bin/ostatsd /system_ext/bin/ostats_pullerd /system_ext/bin/ostats_tpd /system_ext/bin/criticallog /vendor/bin/subsystem_ramdump"
if is_on "disable_data_collection"; then
    log "[DataCollection] 开始 mount 覆盖 6 个采集二进制..."
    DC_OK=0
    for TARGET in $DC_BINS; do
        if [ -f "$TARGET" ]; then
            if mount -o bind "$DUMMY" "$TARGET" 2>/dev/null; then
                log "  ✅ 覆盖成功: $TARGET"
                DC_OK=$((DC_OK + 1))
            else
                log "  ❌ 覆盖失败: $TARGET"
            fi
        else
            log "  ⚠️ 目标不存在，跳过: $TARGET"
        fi
    done
    log "[DataCollection] 完成 $DC_OK/6"
else
    for TARGET in $DC_BINS; do
        umount "$TARGET" 2>/dev/null
    done
    log "[DataCollection] 未启用，跳过"
fi

# ===================== 去温控·档② oiface 属性软抑制（⚠️ 高风险 · 可还原） =====================
# 【原理】oiface = ColorOS 性能调度服务（与温控深度联动）；persist.sys.oiface.enable=0
#        时调度层不再干预温控决策（社区 ThermGuard 同款第一层）。本块只改属性，
#        【不 start/stop 任何进程】——horae/oiface 本体在 onservices 白名单内必须存活。
# 【时机】persist 属性跨重启存活，必须每次开机双向写回，故放 post-fs-data（早于 oiface 启动）。
# 【警告】高风险：属去温控组合的一环，单独关闭本开关不足以恢复整机温控（zone 层见 service.sh 8c）。
# 【回滚】关闭本项 → 按 oiface_orig.txt 保存的原值写回；卸载 → uninstall.sh 4b 同款回写。
OIFACE_ORIG="$WORK_DIR/oiface_orig.txt"
if [ "$LATE_LOAD_ROOT" = "1" ]; then
    # 【临时 root】persist.sys.oiface.enable 是持久属性 → 跳过（不写原值记录，避免污染回滚）
    log "[Thermal] 临时 root：跳过持久化项（persist.sys.oiface.enable）"
elif is_on "disable_thermal_control"; then
    if [ ! -s "$OIFACE_ORIG" ]; then
        _ov=$(getprop persist.sys.oiface.enable 2>/dev/null)
        [ -n "$_ov" ] || _ov=2
        echo "$_ov" > "$OIFACE_ORIG"
    fi
    setprop persist.sys.oiface.enable 0
    log "[Thermal] oiface 软抑制: persist.sys.oiface.enable=$(getprop persist.sys.oiface.enable 2>/dev/null) (期望 0，原值 $(cat "$OIFACE_ORIG" 2>/dev/null))"
else
    if [ -s "$OIFACE_ORIG" ]; then
        setprop persist.sys.oiface.enable "$(cat "$OIFACE_ORIG" 2>/dev/null)"
        log "[Thermal] oiface 回写: persist.sys.oiface.enable=$(getprop persist.sys.oiface.enable 2>/dev/null) (原值 $(cat "$OIFACE_ORIG"))"
    fi
fi

# ===================== 去温控·档③ Oplus 档位表中和（XML bind，真正的主闸门） =====================
# 【背景·2026-12-13 实测（一加 Ace5 / COS16）】内核 0 个 cooling 绑定、thermal-engine 无规则无写句柄，
#   档① 的 zone/mode 与 cur_state 对实际降频【无效】。真正降频来自 Oplus 档位表：
#   /odm/etc/temperature_profile/sys_thermal_control_config.xml
#   （com.oplus.battery 读取 → Oplus performance HAL → vendor.qti.hardware.limits 下发 cpufreq）。
#   实测：原表满载皮肤 ~53°C 就掉到 cpulevel L2（policy0/2/5/7=1920/2438/2438/1939）；
#   中和 globalPolicy 的 cpu/gpu 且 Battery 重读后，同负载皮肤 56°C / cpuss 88°C 仍满频。
# 【做法】每次开机从当前 ROM 原文件【动态生成】中和副本（fail-safe：生成/校验失败即跳过，绝不动原表），
#   把【所有】gear_config 块（globalPolicy + specificScene 等场景表）中 tempGear <= THERMAL_NEUTRAL_MAX_GEAR
#   的 cpu/gpu 改成 -1。默认 9 = 保留 10+ 高温安全档（充电/亮度/禁用摄像头等保护从 gear 8 起仍在）；
#   改 19 = 全档中和（激进，需自担更高温度）。
#   2026-12-13 实测依据：N=7 时皮肤 56.4°C 即进 gear8 掉到 L2（1920/2438/2438/1939）；
#   N=7 时实际温度门槛落在 56~57°C 皮肤，日常游戏会常态触碰，故放宽到 9。
# 改副本、chcon 对齐后 bind 覆盖；Battery 在本阶段之后首读 → 直接读到中和版（无需运行期重启）。
# 【恢复】umount 即还原；uninstall.sh 4b 亦 umount。硬件关机与框架 95/115°C 保护不受影响。
# 【不需要 bootloop 紧急卸载】bind 不跨重启；且 KSU 在 $MODDIR/disable 存在时不再执行本脚本，
#   故无需往上方"紧急恢复清单"再加一条（那一段同一轮里后面仍会重新执行并重新绑定，属既有行为）。
THERMAL_XML="/odm/etc/temperature_profile/sys_thermal_control_config.xml"
THERMAL_NEUTRAL_MAX_GEAR=9
if is_on "disable_thermal_control"; then
    if [ -f "$THERMAL_XML" ]; then
        _tn="$WORK_DIR/thermal_neutral.xml"
        # 计数归一成纯数字：grep 无命中返回 1、文件不可读返回 2，$() 可能拿到空串，
        # 直接用会变成 ""="" 的假相等（fail-open）。tr 滤掉非数字，空则兜 0。
        _tn_cnt() { _v=$(grep -c "$2" "$1" 2>/dev/null | tr -dc '0-9'); echo "${_v:-0}"; }
        _tgc=$(_tn_cnt "$THERMAL_XML" '<gear_config')
        _tneg=$(_tn_cnt "$THERMAL_XML" 'cpu="-1"')
        # 校验链（任一不满足即放弃 bind，原表保持出厂行为）：
        #   ① 原表 gear_config 条数 > 0
        #   ② 输出非空且 gear 条数与原表完全一致（截断/写入失败会立刻掉条数）
        #   ③ 三个结构闭合标签仍在（防尾部截断）
        #   ④ 中和后的 cpu="-1" 条数必须【多于】原表（变换确实生效，防 awk 静默空转）
        if [ "$_tgc" -gt 0 ]; then
            awk -v N="$THERMAL_NEUTRAL_MAX_GEAR" '
              {
                if ($0 ~ /<gear_config/) {
                  if (match($0, /tempGear="[0-9]+"/)) {
                    s = substr($0, RSTART, RLENGTH); gsub(/[^0-9]/, "", s);
                    if (s + 0 <= N) {
                      gsub(/cpu="[0-9-]+"/, "cpu=\"-1\"");
                      gsub(/gpu="[0-9-]+"/, "gpu=\"-1\"");
                    }
                  }
                }
                print
              }
            ' "$THERMAL_XML" > "${_tn}.tmp" 2>/dev/null
            _tgc2=$(_tn_cnt "${_tn}.tmp" '<gear_config')
            _tneg2=$(_tn_cnt "${_tn}.tmp" 'cpu="-1"')
            if [ -s "${_tn}.tmp" ] && [ "$_tgc2" = "$_tgc" ] && [ "$_tneg2" -gt "$_tneg" ] \
               && grep -q '</thermalPolicyConfigItem>' "${_tn}.tmp" 2>/dev/null \
               && grep -q '<globalPolicy>' "${_tn}.tmp" 2>/dev/null \
               && grep -q '</specificScene>' "${_tn}.tmp" 2>/dev/null; then
                mv "${_tn}.tmp" "$_tn" 2>/dev/null
                chmod 644 "$_tn" 2>/dev/null
                chcon u:object_r:vendor_configs_file:s0 "$_tn" 2>/dev/null
                if mount -o bind "$_tn" "$THERMAL_XML" 2>/dev/null; then
                    # 记录挂载时刻（uptime 秒）：boot-completed 用它判断 Battery 是否需要重读
                    cut -d. -f1 /proc/uptime > "$WORK_DIR/thermal_bind_at" 2>/dev/null
                    log "[Thermal] 档③ 中和 Oplus 档位表已挂载: tempGear<=$THERMAL_NEUTRAL_MAX_GEAR → cpu/gpu=-1; gear=$_tgc2; cpu(-1) $_tneg→$_tneg2; 上下文=$(ls -Z "$_tn" 2>/dev/null)"
                else
                    log "[Thermal] 档③ bind 失败（原表不变，按出厂温控运行）"
                fi
            else
                log "[Thermal] 档③ 中和表校验失败(gear ${_tgc2}/${_tgc}, cpu(-1) ${_tneg2}/${_tneg})，跳过 bind（按出厂温控运行）"
                rm -f "${_tn}.tmp" 2>/dev/null
            fi
        else
            log "[Thermal] 档③ 原表读取异常(gear=$_tgc)，跳过 bind（按出厂温控运行）"
        fi
    else
        log "[Thermal] 档③ 未找到 $THERMAL_XML，跳过"
    fi
fi

# ===================== 挂载自检（模块自己记录，不依赖外部手动验证） =====================
# 说明：这些都是【只读】观察（grep /proc/mounts、读文件、ls -Z），
#       不产生任何副作用。结果写入本日志 + service.sh 开机复核。
log "[自检][WiFi] /proc/mounts 中 cnss_diag 挂载数: $(grep -c cnss_diag /proc/mounts 2>/dev/null || true) (期望 4 = /odm 2 条 + persist 2 条)"
log "[自检][WiFi] /odm 源 LOG_PATH_FLAG: $(grep -E 'LOG_PATH_FLAG' "$WIFI_CONF_A" 2>/dev/null | tr -d '\r') (期望 = 0)"
log "[自检][WiFi] persist 副本 LOG_PATH_FLAG: $(grep -E 'LOG_PATH_FLAG' "$WIFI_PERSIST_A" 2>/dev/null | tr -d '\r') (期望 = 0，wifiserver 在 +10s 已 cp 完，此处应为覆盖后结果)"
log "[自检][WiFi] 源A SELinux 上下文: $(ls -Z "$WIFI_CONF_A" 2>/dev/null || echo 读取失败)"
FB_VAL=$(grep -E 'LOG_PATH_FLAG' /data/vendor/wifi/cnss_diag.conf 2>/dev/null | tr -d '\r')
log "[自检][WiFi] 路径3 fallback 配置 /data/vendor/wifi/cnss_diag.conf: ${FB_VAL:-未创建（系统本无此文件）}"
log "[自检][WiFi] 写入目录 tmpfs 化: logs=$(grep -c ' /data/vendor/wifi/logs ' /proc/mounts 2>/dev/null || true) wlan_logs=$(grep -c ' /data/vendor/wifi/wlan_logs ' /proc/mounts 2>/dev/null || true) buffered=$(grep -c ' /data/vendor/wifi/buffered_wlan_logs ' /proc/mounts 2>/dev/null || true) (期望 1/1/1 = 写入只进内存)"
log "[自检][WiFi] 写入目录 /data/vendor/wifi/logs 文件数(tmpfs 内): $(ls -A /data/vendor/wifi/logs 2>/dev/null | wc -l)"
log "[自检][WiFi] 启动状态 wifidriverlog_on=[$(getprop init.svc.wifidriverlog_on 2>/dev/null)] always_on=[$(getprop init.svc.wifidriverlog_always_on 2>/dev/null)] (期望 空或 stopped，绝不能是 running。注：空 = init.svc 属性尚未创建，该 service 从未被 start/stop 引用过，不代表未注册)"
log "[自检][WiFi] 触发条件 qms_setting=$(getprop persist.sys.oplus.wifi.qms_setting 2>/dev/null) assert_panic=$(getprop persist.sys.assert.panic 2>/dev/null) firmware_log=$(getprop sys.oplus.wifi.connect.firmware_log 2>/dev/null) (期望 0/0/空 = 未触发)"
log "[自检][BtLog] /proc/mounts 中 bluetooth/logs 挂载数: $(grep -c 'bluetooth/logs' /proc/mounts 2>/dev/null || true) (期望 1)"
log "[自检][BtLog] 目录上下文: $(ls -Zd "$BTLOG" 2>/dev/null || echo 读取失败)"
log "[自检][BtLog] 目录属主权限: $(stat -c '%a %u:%g' "$BTLOG" 2>/dev/null || echo 读取失败)"
log "[自检][BtLog] tmpfs 内文件数: $(ls -A "$BTLOG" 2>/dev/null | wc -l) （>0 属正常：BT 在 tmpfs 内新建文件，磁盘旧日志已被遮蔽）"
log "[自检][DataCollection] bind 挂载数=$(grep -cE ' /(system_ext/bin/(midasd|ostatsd|ostats_pullerd|ostats_tpd|criticallog)|vendor/bin/subsystem_ramdump) ' /proc/mounts 2>/dev/null || true) (期望 6 = 无 metamodule 时的正常值；⚠️ 装了 metamodule 时 KSU 会在本阶段之后挂 /system/bin tmpfs，此处 bind 可能被遮蔽而条数仍是 6 → service.sh 的 MetaFix 段按尺寸补绑、并据此判定真实生效)"
log "[自检][DataCollection] 启动状态 midasd=[$(getprop init.svc.midasd 2>/dev/null)] ostatsd=[$(getprop init.svc.ostatsd 2>/dev/null)] criticallog=[$(getprop init.svc.criticallog 2>/dev/null)] (本阶段 midasd/ostats* 应为空；criticallog 可能仍 running，由 service.sh 补杀)"
log "[自检][DataCollection] mediametrics 必须正常: init.svc=[$(getprop init.svc.mediametrics 2>/dev/null)] 挂载=$(grep -c ' /system/bin/mediametrics ' /proc/mounts 2>/dev/null || true) (期望 未被 bind，否则 AAudio/Oboe 应用会无声+ANR)"
log "[自检][MGLRU] lru_gen.enabled=$(cat /sys/kernel/mm/lru_gen/enabled 2>/dev/null || echo 读不到) (本模块不写入；内核 CONFIG_LRU_GEN_ENABLED=y → 出厂 0x0003)"

log "[Kernel] 内核参数已移至 service.sh 处理（受 WebUI 开关控制）"
log "========== post-fs-data.sh 执行完毕 =========="
