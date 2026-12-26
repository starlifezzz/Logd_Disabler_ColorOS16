#!/bin/sh
# ============================================================
# 抓取 audit11.js 所需的设备快照 4 件套（config.json / state.json / disabled.txt / all.txt）
# 用法：sh .ci/grab_device_snapshot.sh [输出目录]
#   默认输出到 ${TMPDIR:-/tmp}/audit11_dev（与 audit11.js 的 os.tmpdir()+'/audit11_dev/' 对齐）
# 环境自适应：
#   ① 本机 adb 有设备 → adb（有 root adb 直接执行，否则 su -c）
#   ② 否则本机就是目标机（Termux）→ su -c
#   ③ 都没有 → 报错退出，绝不生成空快照（空快照会让 audit11 假绿/假红）
# 【诚实边界】只做只读采集；不写入设备任何路径。
# ============================================================
set -u
SRC="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-${TMPDIR:-/tmp}/audit11_dev}"
mkdir -p "$OUT" || { echo "❌ 无法创建输出目录: $OUT"; exit 1; }

# ---- 选择采集通道 ----
CH="" SERIAL=""
if command -v adb >/dev/null 2>&1; then
    SERIAL=$(adb devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1; exit}')
    [ -n "$SERIAL" ] && CH="adb"
fi
if [ -z "$CH" ]; then
    if command -v su >/dev/null 2>&1 && su -c id 2>/dev/null | grep -qE 'uid=0'; then
        CH="su"
    fi
fi
if [ -z "$CH" ]; then
    echo "❌ 无可用通道：未发现 adb 设备，本机 su 亦不可用。"
    echo "   请连接 USB / 无线 adb 后重跑，或在设备 Termux 内执行本脚本。"
    exit 1
fi

# 在 root 上下文执行一段 sh 命令（"$1"）
R() {
    if [ "$CH" = "adb" ]; then
        if [ "$ADB_IS_ROOT" = "1" ]; then
            adb -s "$SERIAL" shell "$1"
        else
            adb -s "$SERIAL" shell "su -c \"$1\""
        fi
    else
        su -c "$1"
    fi
}

ADB_IS_ROOT=0
if [ "$CH" = "adb" ]; then
    _uid=$(adb -s "$SERIAL" shell id -u 2>/dev/null | tr -d '\r ')
    [ "$_uid" = "0" ] && ADB_IS_ROOT=1
    echo "通道: adb ($SERIAL)  root=$ADB_IS_ROOT"
else
    echo "通道: 本机 su"
fi

# ---- 采集 ----
R 'cat /data/adb/coloros_optimize/config.json' 2>/dev/null | tr -d '\r' > "$OUT/config.json"
R 'cat /data/adb/logd_disabler/webui_state.json' 2>/dev/null | tr -d '\r' > "$OUT/state.json"
R 'pm list packages -d --user 0 2>/dev/null' | tr -d '\r' | sed 's/^package://' | sort -u > "$OUT/disabled.txt"
R 'pm list packages --user 0 2>/dev/null' | tr -d '\r' | sed 's/^package://' | sort -u > "$OUT/all.txt"

# ---- 失败即报（绝不产空快照）----
FAIL=0
for _f in config.json state.json disabled.txt all.txt; do
    if [ ! -s "$OUT/$_f" ]; then
        echo "❌ 采集为空: $_f"
        FAIL=1
    fi
done
if [ "$FAIL" = "1" ]; then
    echo "   设备路径可能不存在或权限不足（config.json / webui_state.json 需 WebUI 至少打开过一次）"
    exit 1
fi
# state.json 必须是合法 JSON（-s 只保证非空）
if command -v python3 >/dev/null 2>&1; then
    python3 - "$OUT/state.json" <<'PY' || { echo "❌ state.json 不是合法 JSON"; exit 1; }
import json,sys
raw=open(sys.argv[1],encoding='utf-8').read().strip()
if raw:
    json.loads(raw)
PY
fi
echo "✅ 快照已写入: $OUT"
echo "   config.json=$(wc -l < "$OUT/config.json" | tr -d ' ') 行  all.txt=$(wc -l < "$OUT/all.txt" | tr -d ' ') 包  disabled.txt=$(wc -l < "$OUT/disabled.txt" | tr -d ' ') 包"
echo "   下一步: node \"$SRC/.ci/audit11.js\""
