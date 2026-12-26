#!/system/bin/sh
# ============================================================
# ColorOS 优化 安装脚本（customize.sh）
# - 解压模块文件、设权限、检测 ColorOS/OnePlus 环境
# - v2.0：预创建 config.json 数据目录（模块外，升级不覆盖）
# ============================================================
SKIPUNZIP=1

ui_print "- 正在解压模块文件..."
unzip -o "$ZIPFILE" -x 'META-INF/*' -d "$MODPATH" >&2

ui_print "- 设置脚本执行权限..."
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/boot-completed.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
# 注：verify_status.sh 已删除（全仓无调用点的死代码）

ui_print "- 检测系统环境..."
if ! grep -qE "ColorOS|oplus|OnePlus" /system/build.prop /system_ext/build.prop /vendor/build.prop 2>/dev/null; then
    abort "❌ 错误：此模块仅适用于 ColorOS / OnePlus (OPPO) 设备！"
fi

# ============================================================
# 【v2.0】config.json 数据目录初始化
# 路径：/data/adb/coloros_optimize/config.json（模块外）
# 注意：这里【不】主动生成 config.json！
#   - 老用户升级：config.json 不存在但旧 persist 属性有值
#     → 交给 service.sh 首启时一次性迁移，避免配置丢失。
#   - 新用户首装：属性为空 → service.sh 兜底生成全 false。
# 本段仅预创建目录，保证 WebUI/脚本有可写位置。
# ============================================================
CONFIG_DIR="/data/adb/coloros_optimize"
mkdir -p "$CONFIG_DIR"
chmod 0755 "$CONFIG_DIR"
# 【id 回退迁移 2026-12-11】v2.3.32 曾把 id 改为 coloros_optimize，但官方收录要求
#   id 与注册 ID 一致（否则 release 被判 prop-id-mismatch 直接拒收、站点数据过期）。
#   本版 id 已回退为注册 ID Logd_Disabler_ColorOS16，安装目录随之变化，需处理两类残留：
#   1) v2.3.32 的 coloros_optimize 模块目录 → 打 disable 标记避免新旧并行（bind/禁用双跑），
#      并提示用户手动卸载
#   2) 更早版本的配置目录 /data/adb/Logd_Disabler_ColorOS16 → 复制历史配置到现行目录
#   现行配置目录 /data/adb/coloros_optimize 【保持不变】→ 开关设置不丢，无需迁移
#   旧路径字面量必须保留：迁移要靠它们定位历史文件。
PREV_MODULE_DIR="/data/adb/modules/coloros_optimize"
OLD_CONFIG_DIR="/data/adb/Logd_Disabler_ColorOS16"
if [ -d "$OLD_CONFIG_DIR" ]; then
    for _mf in config.json perf.json .guide_shown; do
        if [ -f "$OLD_CONFIG_DIR/$_mf" ] && [ ! -f "$CONFIG_DIR/$_mf" ]; then
            cp -f "$OLD_CONFIG_DIR/$_mf" "$CONFIG_DIR/$_mf" 2>/dev/null && ui_print "- 已迁移旧配置：$_mf"
        fi
    done
fi
if [ -d "$PREV_MODULE_DIR" ] && [ "$PREV_MODULE_DIR" != "$MODPATH" ]; then
    # 【2026-12-11 实测事故】v2.3.32 的 uninstall.sh 里有：
    #   rm -rf "$CONFIG_DIR"          → CONFIG_DIR=/data/adb/coloros_optimize（本版共用）
    #   rm -f  "$ORIG_STATE_FILE"     → 删包归属基线（P1 保护失效）
    #   rm -f  "$WORK_DIR"/{service,post-fs-data,uninstall}.log
    # 即：按"先装新版→重启→卸载旧模块"的顺序操作，旧模块卸载会把本版配置清空
    #   （实测 43 键 → 40 键，7 个开关被恢复为默认，禁用包 120 → 67）。
    # 处理：① 先把现行配置备份到 WORK_DIR 下的私有目录（旧卸载脚本不会碰）
    #       ② 把旧模块的 uninstall.sh 换成安全存根，杜绝它删共用状态
    #       ③ 打 disable 标记，避免新旧脚本并行
    STATE_BACKUP_DIR="/data/adb/logd_disabler/.shared_state_backup"
    mkdir -p "$STATE_BACKUP_DIR"
    for _mf in config.json perf.json .guide_shown; do
        [ -f "$CONFIG_DIR/$_mf" ] && cp -f "$CONFIG_DIR/$_mf" "$STATE_BACKUP_DIR/$_mf" 2>/dev/null
    done
    if [ -f "$PREV_MODULE_DIR/uninstall.sh" ]; then
        cat > "$PREV_MODULE_DIR/uninstall.sh" <<'STUB'
#!/system/bin/sh
# 本模块（id coloros_optimize，v2.3.32）的卸载逻辑已由 ColorOS 优化 v2.3.33 接管。
# 原脚本会 rm -rf /data/adb/coloros_optimize 并删除包归属基线，
# 而这两个路径由新模块继续使用 → 直接卸载会清空用户设置。
# 此处刻意留空：卸载本模块不会改动任何系统状态，回收工作由新模块的 uninstall.sh 负责。
exit 0
STUB
        chmod 0755 "$PREV_MODULE_DIR/uninstall.sh" 2>/dev/null
    fi
    touch "$PREV_MODULE_DIR/disable" 2>/dev/null
    ui_print "- ⚠️ 检测到 v2.3.32 遗留模块 coloros_optimize，已置为禁用"
    ui_print "  其卸载脚本已替换为安全存根（不会删除共用配置与归属基线）"
    ui_print "  请在 KernelSU 管理器中卸载它；配置目录 /data/adb/coloros_optimize 继续沿用"
fi
# 若目录本身无归属（极少数场景），避免覆盖已存在配置
if [ ! -f "$CONFIG_DIR/config.json" ]; then
    ui_print "- 已预创建配置目录：$CONFIG_DIR"
    ui_print "  （config.json 将在首次开机由 service.sh 自动生成）"
fi

# ============================================================
# 【v2.3.38】记录当前内核 boot_id（软重启重放保护，见 post-fs-data.sh 顶部注释）
# 安装发生在系统启动之后 → 本轮 post-fs-data 已经过了；若用户装完不冷重启直接点
# KernelSU「软重启」，post-fs-data.sh 会因 boot_id 相同而跳过重放挂载（防挂载风暴）。
# 冷重启后 boot_id 改变 → 照常执行。读不到 boot_id 则不写，退回原行为。
# ============================================================
WORK_DIR="/data/adb/logd_disabler"
mkdir -p "$WORK_DIR" 2>/dev/null
_bi=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '[:space:]')
if [ -n "$_bi" ]; then
    printf '%s\n' "$_bi" > "$WORK_DIR/.last_boot_id" 2>/dev/null
    ui_print "- 已记录当前 boot_id（软重启重放保护）"
fi

ui_print "✅ 安装完成！重启后请在 KernelSU 管理器中打开 WebUI 进行配置。"
