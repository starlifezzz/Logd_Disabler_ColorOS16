#!/usr/bin/env bash
# late-load 门控离线沙箱测试（v2.3.39 从临时目录固化进仓库）
# - 代码块从【真实脚本】提取（.ci/ll_test/extract.py），桩命令替换 setprop/settings/getprop/am/pm
# - 不触碰设备/系统；所有产物落 .ci/.tmp/（gitignored）
# 用法：bash .ci/sandbox_late_load.sh
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"      # .ci/
REPO="$(cd "$ROOT/.." && pwd)"
WORK="$ROOT/.tmp/ll_test_work"
BIN="$WORK/bin"
if ! python3 "$ROOT/ll_test/extract.py" >/dev/null; then
  echo "❌ extract.py 失败（锚点可能已改，检查 .ci/ll_test/extract.py）"; exit 1
fi
mkdir -p "$BIN" "$WORK/cases"

cat > "$BIN/setprop" <<'EOF'
#!/bin/sh
echo "setprop $*" >> "$CALLS"
EOF
cat > "$BIN/settings" <<'EOF'
#!/bin/sh
echo "settings $*" >> "$CALLS"
if [ "$1" = "get" ]; then echo "${STUB_SETTINGS_GET:-}"; fi
EOF
cat > "$BIN/getprop" <<'EOF'
#!/bin/sh
echo "getprop $*" >> "$CALLS"
echo "${STUB_GETPROP_VAL:-}"
EOF
cat > "$BIN/am" <<'EOF'
#!/bin/sh
echo "am $*" >> "$CALLS"
EOF
cat > "$BIN/pm" <<'EOF'
#!/bin/sh
echo "pm $*" >> "$CALLS"
case "$*" in
  *list\ packages*) for p in ${STUB_PKGS:-}; do echo "package:$p"; done ;;
esac
EOF
chmod +x "$BIN"/*

cat > "$WORK/prelude.sh" <<'EOF'
log() { echo "$1" >> "$LOG"; }
pmx() {
  echo "pm $*" >> "$CALLS"
  case "$*" in
    *list\ packages*) for p in ${STUB_PKGS:-}; do echo "package:$p"; done ;;
  esac
}
pmx_verbose() {
  echo "pm $*" >> "$CALLS"
  case "$*" in
    *enable*)  echo "new state: enabled; Success" ;;
    *)         echo "new state: disabled; Success" ;;
  esac
}
pkg_live_state() { echo enabled; }
record_orig() { :; }
orig_state_of() { echo enabled; }
get_keep() { echo ""; }
kill_pkg_procs() { :; }
is_on() { return 0; }   # 所有开关都当“开”（最坏情况）
is_off() { return 1; }  # 开关不是“显式关闭”
EOF

P=0; F=0
pass() { P=$((P + 1)); echo "  PASS: $1"; }
fail() { F=$((F + 1)); echo "  FAIL: $1"; }
check_has()   { if grep -qE "$1" "$2"; then pass "$3"; else fail "$3（实际输出：$(tr '\n' '|' < "$2")）"; fi; }
check_nohas() { if grep -qE "$1" "$2"; then fail "$3（违规命中：$(grep -E "$1" "$2" | head -2 | tr '\n' '|')）"; else pass "$3"; fi; }

new_case() {
  CASE="$WORK/cases/case_$1"
  rm -rf "$CASE"; mkdir -p "$CASE/work"
  export CALLS="$CASE/calls" LOG="$CASE/log" WORK_DIR="$CASE/work" CLOUD_LOG="$CASE/cloud.log" OIFACE_ORIG="$CASE/work/oiface_orig.txt"
  : > "$CALLS"; : > "$LOG"; : > "$CLOUD_LOG"
  export PATH="$BIN:$PATH"
}
run_blk() {
  LATE_LOAD_ROOT=$1 PMS_READY=1 STUB_PKGS="${STUB_PKGS:-}" WORK="$WORK" bash -c '
    . "$WORK/prelude.sh"
    . "'"$WORK/$2"'"
    '"$3"'
  '
}

echo "═══ 1. 判定函数 is_late_load_root（从 lib/common.sh 提取）═══"
# 三脚本必须调用公共库的 detect_late_load_root（v2.3.39 去重后的契约）
for f in service.sh post-fs-data.sh boot-completed.sh; do
  if grep -q '^detect_late_load_root$' "$REPO/$f"; then pass "$f 调用 detect_late_load_root"; else fail "$f 未调用 detect_late_load_root"; fi
done
det() {
  local envs="$1" mode="$2" fn="${3:-detect_common.sh}"
  env -u KSU_LATE_LOAD -u KSU_RUNTIME_MODE $envs KSU_STUB_MODE="$mode" bash -c '
    . "'"$WORK/$fn"'"
    if is_late_load_root; then echo T; else echo F; fi'
}
[ "$(det KSU_LATE_LOAD=1 false)" = T ] && pass "KSU_LATE_LOAD=1 → 判为临时 root" || fail "KSU_LATE_LOAD=1 未生效"
[ "$(det KSU_RUNTIME_MODE=late-load false)" = T ] && pass "KSU_RUNTIME_MODE=late-load → 判为临时 root" || fail "KSU_RUNTIME_MODE=late-load 未生效"
[ "$(det '' true)" = T ] && pass "无环境变量 + ksud late_load:true → 兜底判为临时 root" || fail "ksud 兜底 true 未生效"
[ "$(det '' runtime)" = T ] && pass "runtime_mode: late-load 兜底 → 判为临时 root" || fail "runtime_mode 兜底未生效"
[ "$(det '' false)" = F ] && pass "无环境变量 + ksud late_load:false（持久 LKM 现状）→ 判为持久 root" || fail "false 分支误判"
[ "$(det '' false detect_noksud.sh)" = F ] && pass "ksud 不存在时不猜 → 按持久 root" || fail "ksud 缺失时误判"

echo "═══ 2. service.sh disable_pkg() ═══"
new_case d_late
run_blk 1 disable_pkg.sh 'disable_pkg com.example.pkg test_key'
check_nohas 'pm (disable|enable)' "$CALLS" "临时 root：disable_pkg 不发任何 pm 命令（含白名单 pm enable 拉回）"
check_has '临时 root：跳过持久化项（pm disable）: com.example.pkg' "$LOG" "临时 root：记录跳过日志"
new_case d_norm
STUB_PKGS=com.example.pkg run_blk 0 disable_pkg.sh 'disable_pkg com.example.pkg test_key'
check_has 'pm disable-user --user 0 com\.example\.pkg' "$CALLS" "正对照：持久 root 照常 pm disable-user"
new_case d_bad
STUB_PKGS=com.example.pkg run_blk 1 disable_pkg_bad.sh 'disable_pkg com.example.pkg test_key'
check_has 'pm disable-user' "$CALLS" "坏样本自证：删掉门控会被测试抓出（pm 被调用）"

echo "═══ 3. service.sh bootfix 段 ═══"
new_case bf_late
STUB_PKGS=com.wifi.masterkey.lite run_blk 1 block_bootfix.sh ':'
check_nohas 'pm (disable|enable)|am force-stop' "$CALLS" "临时 root：bootfix 不 pm disable / 不 force-stop"
check_has '\[BootFix\] 临时 root：跳过持久化项' "$LOG" "临时 root：bootfix 记录跳过日志"
new_case bf_norm
STUB_PKGS=com.wifi.masterkey.lite run_blk 0 block_bootfix.sh ':'
check_has 'pm disable-user --user 0 com\.wifi\.masterkey\.lite' "$CALLS" "正对照：持久 root 照常禁用 bootfix 包"

echo "═══ 4. service.sh DevLock 段 ═══"
new_case dl_late
run_blk 1 block_devlock_service.sh ':'
check_nohas 'settings put|setprop persist\.' "$CALLS" "临时 root：DevLock 不写 Settings.Global / persist 属性"
check_has '\[DevLock\] 临时 root：跳过持久化项' "$LOG" "临时 root：DevLock 记录跳过日志"
new_case dl_norm
run_blk 0 block_devlock_service.sh ':'
check_has 'settings put global development_settings_enabled 1' "$CALLS" "正对照：持久 root 照常 settings put"
check_has 'setprop persist\.dev\.option\.lock 0' "$CALLS" "正对照：持久 root 照常清 lock 属性"

echo "═══ 5. service.sh Preload 段 ═══"
new_case pl_late
run_blk 1 block_preload_service.sh ':'
check_nohas 'setprop persist\.' "$CALLS" "临时 root：Preload 不写 persist.sys.preload"
check_has '\[SysProps\] 临时 root：跳过持久化项' "$LOG" "临时 root：Preload 记录跳过日志"
new_case pl_norm
run_blk 0 block_preload_service.sh ':'
check_has 'setprop persist\.sys\.preload 0' "$CALLS" "正对照：持久 root 照常写 persist.sys.preload=0"

echo "═══ 6. post-fs-data.sh oiface 段 ═══"
new_case oi_late
run_blk 1 block_oiface_postfs.sh ':'
check_nohas 'setprop persist\.' "$CALLS" "临时 root：oiface 不写 persist.sys.oiface.enable"
[ ! -e "$WORK_DIR/oiface_orig.txt" ] && pass "临时 root：不写原值记录（不污染回滚）" || fail "临时 root 仍写了 oiface_orig.txt"
check_has '\[Thermal\] 临时 root：跳过持久化项（persist\.sys\.oiface\.enable）' "$LOG" "临时 root：oiface 记录跳过日志"
new_case oi_norm
run_blk 0 block_oiface_postfs.sh ':'
check_has 'setprop persist\.sys\.oiface\.enable 0' "$CALLS" "正对照：持久 root 照常写 oiface=0"
[ -s "$WORK_DIR/oiface_orig.txt" ] && pass "正对照：持久 root 记录 oiface 原值" || fail "正对照未记录原值"

echo "═══ 7. boot-completed.sh DevLock 兜底段 ═══"
new_case bc_late
run_blk 1 block_devlock_bootcompleted.sh ':'
check_nohas 'settings put' "$CALLS" "临时 root：boot-completed 不写 development_settings_enabled"
check_has '\[DevLock\] 临时 root：跳过持久化项（development_settings_enabled）' "$CLOUD_LOG" "临时 root：boot-completed 记录跳过日志"
new_case bc_norm
run_blk 0 block_devlock_bootcompleted.sh ':'
check_has 'settings put global development_settings_enabled 1' "$CALLS" "正对照：持久 root 照常 settings put"

echo "════════ 沙箱结果：$P 通过 / $F 失败 ════════"
[ "$F" = 0 ]
