#!/bin/bash
SRC="$(cd "$(dirname "$0")/.." && pwd)"   # 项目根（本脚本位于 .ci/ 下，自动定位）
T="${TMPDIR:-$SRC/.ci/.tmp}"   # 临时目录：Termux 的 TMPDIR 可写，否则退回 .ci/.tmp（已 gitignore）
CI="$(cd "$(dirname "$0")" && pwd)"   # 门禁脚本自身目录（.ci/），预置对拍脚本放这里
# 【门禁自身 bug 修复 2026-10-31】.ci/.tmp 被 .gitignore:5 忽略 → 新克隆/清理过的工作区
#   必然没有这个目录，而下面多处用 `> $T/xxx` 写文件 → 3 条断言假红：
#     FileNotFoundError: .ci/.tmp/i.js / feat.txt；行 548: .ci/.tmp/aw.out 不存在
#   门禁必须自建临时目录，不能依赖工作区里"恰好"存在。
mkdir -p "$T" 2>/dev/null
P=0; F=0
ok(){ P=$((P+1)); printf "  ✅ %s\n" "$1"; }
no(){ F=$((F+1)); printf "  ❌ %s\n" "$1"; }
chk(){ if eval "$2"; then ok "$1"; else no "$1"; fi; }

# ---- L2 分层后的应用自有 CSS 路径（加载顺序：tokens → base → components → pages → theme）----
AST="$SRC/webroot/assets"
CSS_TOK="$AST/app.tokens.css"
CSS_BASE="$AST/app.base.css"
CSS_COMP="$AST/app.components.css"
CSS_PAGES="$AST/app.pages.css"
CSS_THEME="$AST/app.theme.crt.css"
CSS_ALL="$CSS_TOK $CSS_BASE $CSS_COMP $CSS_PAGES $CSS_THEME"
# 公共库 / 拆分后的 WebUI 数据与纯函数文件（v2.3.39 架构整理）
COMMON="$SRC/lib/common.sh"          # log / is_on / is_off / get_keep / late-load / pmx / 开关键表
FEAT="$AST/features.js"              # FEATURES 数据表（原 index.html 内）
CORE="$AST/app-core.js"              # WebUI 纯函数（原 index.html methods 内）

echo "═══ A. 语法 ═══"
for f in service.sh uninstall.sh post-fs-data.sh customize.sh boot-completed.sh lib/common.sh; do
  if sh -n "$SRC/$f" 2>/dev/null; then ok "sh -n $f"; else no "sh -n $f"; fi
done
python3 -c "
import re,subprocess
s=open('$SRC/webroot/index.html',encoding='utf-8').read()
js='\n'.join(re.findall(r'<script>(.*?)</script>',s,re.S))
for extra in ('$FEAT', '$CORE'):
    js += '\n' + open(extra,encoding='utf-8').read()
open('$T/i.js','w',encoding='utf-8').write(js)
raise SystemExit(0 if subprocess.run(['node','--check','$T/i.js'],capture_output=True).returncode==0 else 1)" \
  && ok "node --check index.html + features.js + app-core.js" || no "node --check index.html"

echo "═══ B. enable_mglru / lru_gen 移除审计 ═══"
chk "service.sh 不再读开关 is_on enable_mglru" "! grep -q 'is_on \"enable_mglru\"' $SRC/service.sh"
chk "service.sh 不再写 lru_gen/enabled"      "! grep -q 'lru_gen/enabled' $SRC/service.sh"
chk "service.sh 无 [MGLRU] 运行日志"          "! grep -q '\[MGLRU\]' $SRC/service.sh"
chk "index.html 无 enable_mglru 条目"         "! grep -q 'enable_mglru' $SRC/webroot/index.html"
chk "post-fs-data 无 enable_mglru 引用"       "! grep -q 'enable_mglru' $SRC/post-fs-data.sh"
chk "uninstall.sh 仍保留兜底 echo 0x0003"     "grep -q 'echo 0x0003 > /sys/kernel/mm/lru_gen' $SRC/uninstall.sh"
chk "uninstall.sh 不写 0x0000"                "! grep -q 'echo 0x0000 > /sys/kernel/mm/lru_gen' $SRC/uninstall.sh"
# 只审计会被开机执行的脚本（post-fs-data/service/customize/boot-completed），排除 uninstall 的兜底
grep -n 'echo 0x' $SRC/service.sh $SRC/post-fs-data.sh $SRC/customize.sh $SRC/boot-completed.sh 2>/dev/null | grep -q 'lru_gen' \
  && no "开机脚本仍在写 lru_gen" || ok "开机脚本完全不写 lru_gen（仅 uninstall 兜底 0x0003）"

echo "═══ C. 开关数量与同步 ═══"
AK=$(grep -m1 'ALL_KEYS="' $COMMON | sed 's/.*ALL_KEYS="//;s/".*//')
N=$(echo $AK | wc -w)
[ "$N" = "38" ] && ok "ALL_KEYS 数量 = 38" || no "ALL_KEYS = $N (期望 38)"
# 【v2.3.39】ALL_KEYS / KEEP_KEYS 抽到 lib/common.sh 单一来源；service.sh 内不得再有副本
C1=$(grep -c 'ALL_KEYS="' $COMMON); C0=$(grep -c 'ALL_KEYS="' $SRC/service.sh)
[ "$C1" = "1" ] && [ "$C0" = "0" ] && ok "ALL_KEYS 只有 1 处定义（lib/common.sh），service.sh 无副本" \
  || no "ALL_KEYS 定义处：common=$C1 service=$C0（期望 1 / 0）"
grep -m1 'ALL_KEYS="' $COMMON | grep -q enable_mglru && no "ALL_KEYS 仍含 enable_mglru" || ok "ALL_KEYS 已无 enable_mglru"
# 【不再按行号取】原写法 sed -n '101p' 一旦 service.sh 增删行就指向别的行 → 假绿。
[ "$(cat $COMMON $SRC/service.sh | grep -c 'ALL_KEYS=".*enable_mglru')" = "0" ] && ok "ALL_KEYS 各处均无 enable_mglru" || no "ALL_KEYS#2 仍含 enable_mglru"

echo "═══ D. FEATURES ↔ ALL_KEYS 一一对应 ═══"
python3 - "$SRC" "$T" <<'PY'
import re,sys,os
src,tmp=sys.argv[1],sys.argv[2]
s=open(f'{src}/webroot/assets/features.js',encoding='utf-8').read()
i=s.find('var FEATURES'); j=s.find('\n];',i)
blk=s[i:j]
feats=re.findall(r"key: '([a-z_0-9]+)'",blk)+re.findall(r"subGroupKey: ['\"]([a-z_0-9]+)['\"]",blk)
feats=list(dict.fromkeys(feats))
svc=open(f'{src}/lib/common.sh',encoding='utf-8').read()
ak=re.search(r'^ALL_KEYS="([^"]+)"',svc,re.M).group(1).split()
extra=[k for k in feats if k not in ak]
missing=[k for k in ak if k not in feats]
open(f'{tmp}/feat.txt','w').write("%d\n%s\n%s\n" % (len(feats), ','.join(extra), ','.join(missing)))
print(f"  FEATURES keys = {len(feats)}")
if not extra and not missing and len(feats)==38:
    print(f"  ✅ FEATURES == ALL_KEYS == 38，无缺无多")
else:
    print(f"  ❌ extra={extra} missing={missing}")
PY
[ "$(sed -n 1p $T/feat.txt)" = "38" ] && [ -z "$(sed -n 2p $T/feat.txt)" ] && [ -z "$(sed -n 3p $T/feat.txt)" ] \
  && ok "FEATURES ↔ ALL_KEYS 一致(38)" || no "FEATURES ↔ ALL_KEYS 不一致"

echo "═══ E. 核心功能仍完整 ═══"
BINS="midasd ostatsd ostats_pullerd ostats_tpd criticallog subsystem_ramdump"
for b in $BINS; do
  n=$(grep -c "$b" $SRC/post-fs-data.sh); m=$(grep -c "$b" $SRC/service.sh); u=$(grep -c "$b" $SRC/uninstall.sh)
  [ "$n" -ge 1 ] && [ "$m" -ge 1 ] && [ "$u" -ge 1 ] && ok "6二进制 $b 三处齐全 (pfs=$n svc=$m un=$u)" || no "$b pfs=$n svc=$m un=$u"
done
# --- v2.3.10 回归：mediametrics 必须【不在】禁用清单，但仍需在三处出现（兜底/注释）---
DCBINS=$(grep -h '^DC_BINS=' $SRC/post-fs-data.sh)
case "$DCBINS" in
  *mediametrics*) no "DC_BINS 仍含 mediametrics（会导致 Oboe/AAudio 应用无声+ANR）";;
  *) ok "DC_BINS 已移除 mediametrics";;
esac
grep -q '完成 \$DC_OK/6' $SRC/post-fs-data.sh && ok "post-fs-data 完成计数 = /6" || no "完成计数不是 /6"
grep -q '期望 6' $SRC/post-fs-data.sh && ok "post-fs-data 自检期望 6" || no "自检未改期望 6"
grep -q '期望 6' $SRC/service.sh && ok "service.sh 复核期望 6" || no "复核未改期望 6"
grep -q '_dc_scan midasd ostatsd ostats_pullerd ostats_tpd criticallog subsystem_ramdump' $SRC/service.sh \
  && ok "service.sh 杀进程清单 = 6 个采集二进制（_dc_scan 三路枚举）" || no "service.sh 杀进程清单缺失或含 mediametrics"
# v2.3.32：pkill -9 -x 因 comm 被内核截断 15 字符，subsystem_ramdump(18) 永不匹配 → 死代码
grep -q 'pkill -9 -x "\$dcproc"' $SRC/service.sh \
  && no "仍用 pkill -9 -x（comm 15 字符截断，subsystem_ramdump 永不匹配，且不看返回码 = 假绿）" \
  || ok "已弃用 pkill -9 -x（改 kill -9 <pid>）"
grep -q '^_dc_scan()' $SRC/service.sh && ok "三路取证函数 _dc_scan 在位" || no "缺 _dc_scan 三路取证函数"
grep -q 'mediametrics 检查' $SRC/service.sh && ok "service.sh 含 mediametrics 复核（v2.3.32 措辞）" || no "缺 mediametrics 复核"
# v2.3.32：COS17 上 init.svc.mediametrics 为空，写死"期望 running"会假红
grep -q '期望 running' $SRC/service.sh \
  && no "service.sh 仍写死 mediametrics 期望 running（COS17 init.svc 为空 → 假红）" \
  || ok "已去掉 mediametrics 期望 running（改判据 = 未被 bind）"
grep -q "checkCmd: 'pgrep -x logd" $FEAT \
  && no "disable_logd 的 checkCmd 仍用 pgrep（进程名改写即失明）" \
  || ok "disable_logd checkCmd 已改按 dummy 尺寸判定"
grep -q 'mediametrics 必须正常' $SRC/post-fs-data.sh && ok "post-fs-data 增加 mediametrics 正常复核" || no "缺 mediametrics 正常复核"
grep -q 'mediametrics 必须' $FEAT && ok "WebUI verifyCmd 含 mediametrics 回归项" || no "WebUI 缺 mediametrics 回归项"
PKGS="com.heytap.htms com.heytap.mcs com.heytap.mydevices com.oplus.pantanal.ums com.oppo.ctautoregist com.oplus.thirdkit"
T9=$(grep -c 'disable_telemetry_cloud|' $SRC/service.sh)
[ "$T9" = "1" ] && ok "PKG_TABLE 含 disable_telemetry_cloud" || no "PKG_TABLE 缺失"
for p in $PKGS; do
  grep -q "$p" $SRC/service.sh || { no "service.sh 缺 $p"; continue; }
  grep -q "$p" $SRC/uninstall.sh && ok "遥测包 $p 双处齐全" || no "$p uninstall 缺"
done
for p in com.coloros.note com.coloros.alarmclock com.oplus.blur com.oplus.gesture com.oplus.location; do
  grep -q "disable_telemetry_cloud|$p" $SRC/service.sh && no "保护名单 $p 被误入" || ok "保护名单未入 telemetry: $p"
done

echo "═══ F. checkCmd P1-B 修复 ═══"
NOLD=$(grep -c "checkCmd: 'pm list packages --user 0 2>/dev/null" $FEAT)
[ "$NOLD" = "0" ] && ok "旧写法残留 = 0" || no "旧写法残留 = $NOLD"
NNEW=$(grep -c "checkCmd: 'pm list packages -d --user 0 2>/dev/null | grep -qF \"package:" $FEAT)
[ "$NNEW" = "22" ] && ok "新写法 = 22" || no "新写法 = $NNEW (期望 22)"
NJS=$(grep -c "pm list packages -d --user 0 2>/dev/null | grep -qF \"package:\\\$p\"" $FEAT)
[ "$NJS" -ge 1 ] && ok "动态生成器仍用 -d (=$NJS)" || no "动态生成器丢失"

echo "═══ F2. 遥测子项「检测中」修复（v2.3.14）═══"
grep -q 'pkgStateUnknown: function(key, pkg)' $SRC/webroot/index.html && ok "pkgStateUnknown 方法存在" || no "缺 pkgStateUnknown 方法"
NU=$(grep -c 'v-if="pkgStateUnknown(item.key, p)"' $SRC/webroot/index.html)
[ "$NU" = "2" ] && ok "两处子开关都走检测中分支 (=$NU)" || no "检测中分支 = $NU (期望 2)"
NOLD2=$(grep -c 'v-if="!pkgStateDisabled(item.key, p)"' $SRC/webroot/index.html)
[ "$NOLD2" = "0" ] && ok "旧的直判 未优化 分支 = 0" || no "仍有 $NOLD2 处旧的直判分支"
grep -q '.opt-hint.checking' $CSS_ALL && ok "checking 样式存在" || no "缺 .opt-hint.checking 样式"
grep -q '检测中' $SRC/webroot/index.html && ok "文案「检测中」已写入" || no "缺「检测中」文案"

echo "═══ F3. missing 态修复（父开子关真凶）═══"
grep -q 'pkgStateMissing: function(key, pkg)' $SRC/webroot/index.html && ok "pkgStateMissing 方法存在" || no "缺 pkgStateMissing 方法"
NM=$(grep -c 'v-else-if="pkgStateMissing(item.key, p)"' $SRC/webroot/index.html)
[ "$NM" = "2" ] && ok "两处子开关都有「未安装」分支 (=$NM)" || no "未安装分支 = $NM (期望 2)"
ND=$(grep -c ':disabled="pkgStateMissing(item.key, p)"' $SRC/webroot/index.html)
[ "$ND" = "2" ] && ok "两处子开关 missing 时禁用 (=$ND)" || no "missing 禁用 = $ND (期望 2)"
grep -q 'com.oplus.midas 在 PKG110 上不存在' $SRC/webroot/index.html && ok "注释记录了 missing 包证据（midas 实测缺包）" || no "缺证据注释"
grep -q 'webui_state.json' $SRC/webroot/index.html && ok "UI 状态落盘诊断已加" || no "缺 webui_state.json 落盘"
grep -q '_tel_on=0; is_on "disable_telemetry_cloud"' $SRC/service.sh && ok "Telemetry 复核期望值已随开关动态" || no "复核期望值仍写死"
grep -q '关键包状态=\$(' $SRC/service.sh && no "复核行仍是内联 \$(...) 拼期望" || ok "复核行已改为读 \$_tel_now"

echo "═══ F4. 白名单「已保留」修复（父开子关主因）═══"
grep -q 'v-else-if="isKept(item.key, p)" class="opt-hint kept"' $SRC/webroot/index.html \
  && ok "子开关识别白名单" || no "子开关未识别白名单"
NK=$(grep -c 'class="opt-hint kept"' $SRC/webroot/index.html)
[ "$NK" = "2" ] && ok "两处子开关都有「已保留」分支 (=$NK)" || no "已保留分支 = $NK (期望 2)"
# 顺序：「已保留」那一行的下一行必须就是「未优化」分支，否则白名单包仍会被标未优化
NO=$(grep -A1 'class="opt-hint kept"' $SRC/webroot/index.html | grep -c 'v-else-if="!pkgStateDisabled(item.key, p)"')
[ "$NO" = "2" ] && ok "「已保留」正好排在「未优化」之前 (=$NO)" || no "「已保留」顺序错误 (= $NO，期望 2)"
grep -q '\.opt-hint\.kept{' $CSS_ALL && ok "kept 专用样式存在" || no "缺 .opt-hint.kept 样式"
grep -q 'v-else-if="isKept(item.key, p)" class="opt-hint kept">已保留' $SRC/webroot/index.html && ok "文案「已保留」已写入" || no "缺「已保留」文案"

echo "═══ F5. 1:1 联动模型（一/二级=编组按钮，三级=实际开关）═══"
# 病灶：聚合结果回写意图 —— 一个子包关掉就把整组 config 翻 false → 开机整组被恢复
# 注意：注释里会引用旧代码作反例，所以只查函数体本身
SP=$(sed -n "$(grep -n 'syncParentSwitch: function' $SRC/webroot/index.html | head -1 | cut -d: -f1),+22p" $SRC/webroot/index.html)
echo "$SP" | grep -q 'config\[item\.key\] *= *allDisabled' && no "syncParentSwitch 仍把聚合回写 config" || ok "syncParentSwitch 不再回写 config"
echo "$SP" | grep -q "delete this.config\[item.key + '_keep'\]" && no "syncParentSwitch 仍会清掉白名单" || ok "syncParentSwitch 不再清白名单"
echo "$SP" | grep -q "writeConfig()" && no "syncParentSwitch 仍在写盘" || ok "syncParentSwitch 只读显示、不写盘"
echo "$SP" | grep -q "if (!item.pkgs || !item.pkgs.length) return;" && ok "无 pkgs 的 item 不被聚合覆盖（规格4）" || no "缺无 pkgs 早返回"
# 一级(subGroup)同样只写显示
SS=$(sed -n "$(grep -n 'syncSubGroupSwitch: function' $SRC/webroot/index.html | head -1 | cut -d: -f1),+24p" $SRC/webroot/index.html)
echo "$SS" | grep -q "config\[ssk\] *= *allOn" && no "syncSubGroupSwitch 仍回写 config[subKey]" || ok "syncSubGroupSwitch 不回写 config[subKey]"
echo "$SS" | grep -q "writeConfig()" && no "syncSubGroupSwitch 仍在写盘" || ok "syncSubGroupSwitch 只读显示、不写盘"
# 三级=实际开关项：pm 成功后修意图，保证能活过重启
grep -q "组意图 .* → true，白名单锁定其余" $SRC/webroot/index.html && ok "三级开时修正组意图+白名单（重启 1:1）" || no "缺三级意图修正"
# 显示必须按【实际】聚合，而不是读 config
grep -q "self.syncParentSwitch(item);" $SRC/webroot/index.html && ok "level-2 按真实 pm 状态聚合父开关" || no "level-2 未按实际聚合"
grep -q "s.enabled = hasPkgs ? (cfgEnabled && keepList.length === 0) : cfgEnabled;" $SRC/webroot/index.html \
  && ok "level-1 显示 = config 且白名单为空（规格3）" || no "level-1 显示语义未改"

echo "═══ G. 硬止损违禁扫描 ═══"
for f in service.sh post-fs-data.sh customize.sh boot-completed.sh uninstall.sh; do
  c=$(grep -cE "mount -o rw,remount /system|setenforce 0|rm -rf /(system|vendor|odm|product)" $SRC/$f 2>/dev/null)
  [ "$c" = "0" ] && ok "违禁命令 0: $f" || no "违禁命令 $c: $f"
done
for b in system_server zygote zygote64 surfaceflinger oplus.security.server oplus.sensor; do
  grep -vE '^\s*#' $SRC/service.sh | grep -qE "(pkill|pm disable|am force-stop)[^\n]*\b$b\b" && no "黑名单命中 $b" || ok "黑名单未命中 $b"
done
grep -q '^#!/system/bin/sh' $SRC/service.sh && grep -q '^#!/system/bin/sh' $SRC/post-fs-data.sh && grep -q '^#!/system/bin/sh' $SRC/uninstall.sh \
  && ok "shebang 3/3" || no "shebang 缺失"

echo "═══ H. 版本一致性 ═══"
V=$(grep '^version=' $SRC/module.prop|cut -d= -f2); VC=$(grep '^versionCode=' $SRC/module.prop|cut -d= -f2)
JV=$(python3 -c "import json;print(json.load(open('$SRC/update.json'))['version'])")
JVC=$(python3 -c "import json;print(json.load(open('$SRC/update.json'))['versionCode'])")
# 【2026-11-14】不再钉死具体版本号。钉死 = 每次 bump 必红 2 条，久红就形成
#   「2 红是正常的」惯性 —— 这正是门禁失效的标准路径。
#   （2026-11-05 幽灵更新事故中，门禁旧断言反过来逼着去改 update.json。）
#   改为校验【格式】而非【数值】：具体版本号由人决定，门禁不参与。
printf '%s' "$V" | grep -qE '^v[0-9]+\.[0-9]+\.[0-9]+$' \
  && ok "module.prop version 格式合法（$V，vX.Y.Z）" \
  || no "module.prop version 格式非法（应为 vX.Y.Z）: $V"
case "$VC" in
  ''|*[!0-9]*) no "module.prop versionCode 非纯数字: $VC" ;;
  *) [ "$VC" -gt 0 ] && ok "module.prop versionCode 为正整数（$VC）" || no "module.prop versionCode 必须 >0: $VC" ;;
esac
# 【v2.3.27-fix 2026-11-08】update.json 只允许 ≤ module.prop，不再要求相等。
#   原因：update.json 由 release 工作流在【发版时】生成并推回 main；
#   main 上的 module.prop 可以提前 bump（开发中的下一版），此时 update.json
#   必须继续指向【已发布】的版本，否则就是"幽灵更新"：
#   用户被提示升级到一个不存在的 release → zipUrl 404 → 装不上 → 提示永远消不掉。
#   （2026-11-08 社区实报：2.3.23/56 用户一直被告知要更新到未发布的 2.3.27/60）
#   反向保护仍然保留：update.json > module.prop 判红。
JVC_N=$(printf '%s' "$JVC" | tr -dc '0-9'); VC_N=$(printf '%s' "$VC" | tr -dc '0-9')
[ -n "$JVC_N" ] && [ -n "$VC_N" ] && [ "$JVC_N" -le "$VC_N" ] \
  && ok "update.json versionCode=$JVC ≤ module.prop=$VC（不高于开发版本，无幽灵更新）" \
  || no "update.json versionCode=$JVC > module.prop=$VC（会提示升级到不存在的版本）"
JZ=$(python3 -c "import json;print(json.load(open('$SRC/update.json'))['zipUrl'])")
echo "$JZ" | grep -qE -- "-$JVC-$JV\.zip$" \
  && ok "update.json zipUrl 资产名与自身版本自洽（…-$JVC-$JV.zip）" \
  || no "update.json zipUrl 与自身 version/versionCode 不符: $JZ"
# H2) 【v2.3.23】KernelSU Modules 上架元数据一致性
#     module.yaml 的 id 必须与 module.prop 完全一致（大小写敏感），否则上架校验报错
if [ -f "$SRC/module.yaml" ]; then
  MYID=$(sed -n 's/^id:[[:space:]]*//p' $SRC/module.yaml | head -1 | tr -d '\r')
  PID=$(grep '^id=' $SRC/module.prop | cut -d= -f2)
  [ "$MYID" = "$PID" ] && ok "module.yaml id 与 module.prop 一致（$MYID）" || no "module.yaml id=$MYID ≠ module.prop id=$PID"
  grep -qE '^schemaVersion:[[:space:]]*1[[:space:]]*$' $SRC/module.yaml && ok "module.yaml schemaVersion=1" || no "module.yaml schemaVersion 不是 1"
  MD=$(sed -n 's/^description:[[:space:]]*//p' $SRC/module.yaml | head -1 | tr -d '\r')
  [ -f "$SRC/$MD" ] && ok "module.yaml 描述文件存在（$MD）" || no "module.yaml 描述文件缺失: $MD"
  # 上架要求 zipUrl 指向真实资产名；KSU 官方 action 产出 id-versionCode-version.zip
  echo "$JZ" | grep -qE -- "/[A-Za-z0-9_]+-$JVC-$JV\.zip$" && ok "update.json zipUrl 用 KSU action 资产名（{id}-$JVC-$JV.zip）" || no "update.json zipUrl 与 KSU action 资产名不符: $JZ"
else
  no "缺 module.yaml（KernelSU Modules 上架必需）"
fi

echo
echo "═══ F6. 二级开关 → 一级实时联动（v2.3.15 实测 bug 回归）═══"
# 实测：打开「屏幕」一级 → 关「全局搜索」二级 → 一级仍显示开；直到关「速览」的三级才掉。
# 病因：onPkgSwitch(三级) 会调 syncSubGroupSwitch，onSwitchChange(二级) 从不调。
# 窗口 60→75：onSwitchChange 于 v2.3.19 增加去温控二次确认门（+15 行），窗口须覆盖函数全体现有体
# 窗口 75→100：临时 root（late-load）二次确认门再 +16 行，须继续覆盖到合成一级回滚分支
ON2=$(sed -n "$(grep -n 'onSwitchChange: function' $SRC/webroot/index.html|head -1|cut -d: -f1),+100p" $SRC/webroot/index.html)
echo "$ON2" | grep -q 'this\.syncSubGroupSwitch(item\.key);' && ok "onSwitchChange 会重算一级" || no "onSwitchChange 没调 syncSubGroupSwitch（旧 bug）"
echo "$ON2" | grep -q 'if (item\.synthetic && item\.subItems)' && ok "一级回滚会连带回滚其下二级（规格1）" || no "缺合成一级回滚联级"
echo "$ON2" | grep -q '属性写入失败：回滚所有 UI 状态' && ok "保留属性写入失败回滚分支" || no "误删回滚分支"
# 反向：不得在一级合成项上误把聚合值当意图
echo "$ON2" | grep -q 'delete self\.config\[item\.key + ._keep.\];' && ok "二级开/关会清掉该项白名单（意图纯净）" || no "二级未清白名单"
# 结构性确认：合成一级的 key 来自"组内第一个 item 的 subGroupKey"(1776 行)
# → 任何带 subGroup 的 item 都必须有 subGroupKey，否则一旦它排到首位，一级 key 会变空串
node -e "
const fs=require('fs');const h=fs.readFileSync('$FEAT','utf8');
const s=h.indexOf('var FEATURES = ['),e=h.indexOf('\\n];',s);
const F=eval('('+h.slice(s,e+3).replace(/^var FEATURES = /,'').replace(/;\\s*$/,'')+')');
let g=0,m=0,scr=0,sp=0,union=new Set();
F.forEach(gr=>(gr.items||[]).forEach(i=>{ if(!i.subGroup)return; g++;
  if(!i.subGroupKey)m++;
  if(i.subGroup==='屏幕服务'){scr++; (i.pkgs||[]).forEach(p=>union.add(p));}
  if(i.key==='disable_speedview')sp+=(i.pkgs||[]).length; }));
process.exit(g>0&&m===0&&scr===2&&sp===2&&union.size===3?0:1);" && ok "所有带 subGroup 的 item 均有 subGroupKey；屏幕服务=2 项/3 包" || no "结构与实测不符"

echo "═══ F7. 命令 ↔ WebUI 全量对拍（脚本 xmap2 / xmap3）═══"
node "$CI/xmap2.js" >/dev/null 2>&1 && ok "PKG_TABLE+特殊块 23 个键逐包一致、keep 传参齐全" || { no "xmap2 对拍失败"; node "$CI/xmap2.js" 2>&1 | grep '❌' | sed 's/^/       /'; }
node "$CI/xmap3.js" >/dev/null 2>&1 && ok "36 键双向覆盖 / verifyCmd 可解析 / 方向同向 / 特殊块有实现" || { no "xmap3 对拍失败"; node "$CI/xmap3.js" 2>&1 | grep '❌' | sed 's/^/       /'; }
# 不变量：KEEP_KEYS 必须等于「所有 ≥2 包的功能」+「block_ota/block_ads 特殊块」
node -e "
const fs=require('fs');
const sh=fs.readFileSync('$COMMON','utf8');
const h=fs.readFileSync('$FEAT','utf8');
const KEEP=new Set(((sh.match(/KEEP_KEYS=\"([^\"]+)\"/)||[])[1]||'').split(/\s+/).filter(Boolean).map(k=>k.replace(/_keep$/,'')));
const s=h.indexOf('var FEATURES = ['),e=h.indexOf('\n];',s);
const F=eval('('+h.slice(s,e+3).replace(/^var FEATURES = /,'').replace(/;\s*$/,'')+')');
const need=new Set();
F.forEach(g=>(g.items||[]).forEach(i=>{ if(i.pkgs&&i.pkgs.length>1) need.add(i.key); }));
const miss=[...need].filter(k=>!KEEP.has(k));
process.exit(miss.length?1:0);" && ok "KEEP_KEYS 覆盖全部多包功能（不变量成立）" || no "KEEP_KEYS 仍缺多包键"

echo "═══ F8. 服务端复核期望值必须扣除 WebUI 白名单（v2.3.15）═══"
grep -q '_tel_total=' $SRC/service.sh && ok "Telemetry 期望值改为「已安装总数」动态计算" || no "仍写死期望 8"
grep -q '_tel_exp=\$((_tel_exp-1))' $SRC/service.sh && ok "期望值会逐个扣减 _keep 白名单" || no "未扣除白名单"
grep -q 'WebUI白名单 $_tel_keep' $SRC/service.sh && ok "日志直接打印白名单内容便于排查" || no "日志未打印白名单"
! grep -q '期望 8 = 全部已禁用' $SRC/service.sh && ok "硬编码「期望 8」已清除" || no "仍残留硬编码期望 8"

echo "═══ F9. v2.3.17 四项需求回归（缺陷1/缺陷2/未安装提示/全局搜索）═══"
IDX=$SRC/webroot/index.html
# ---- 缺陷1：syncParentSwitch 对 missing 的判定必须与 checkItem 同源 ----
SP=$(sed -n '/syncParentSwitch: function/,/^    },/p' $IDX)
echo "$SP" | grep -q "v === 'missing'" && ok "syncParentSwitch 显式处理 'missing'" || no "仍只认 'disabled'"
echo "$SP" | grep -q "keepList.indexOf(p) < 0" && ok "missing 判定纳入本项 _keep（与 checkItem 同源）" || no "missing 未纳入白名单"
echo "$SP" | grep -q "item.synthetic && item.subItems" && ok "合成一级 missing 按子项 owner 意图推导" || no "合成一级 missing 推导缺失"
echo "$SP" | grep -q "ownerKeep.indexOf(p) < 0" && ok "合成一级 missing 也纳入子项白名单" || no "合成一级 missing 未纳入子项白名单"
echo "$SP" | grep -q "allDisabled" && no "残留 allDisabled（旧的只认 disabled 逻辑）" || ok "旧 allDisabled 逻辑已移除"
# 静态语义不变量：config=false + 包全 enabled → 必须落到 return false（显示关）
echo "$SP" | grep -q "return v === 'enabled';" && no "误把「实际已启用」当成达标" || ok "expected=启用 时仅 missing/其他不算达标"
# ---- 缺陷2（v2.3.19-fix 反转）：恢复路径【禁止】install-existing（会复活用户卸载的包）----
ON=$(sed -n '/onPkgSwitch: function/,/^    },/p' $IDX)
! echo "$ON" | grep -q "install-existing" && ok "恢复路径无 install-existing（不复活用户卸载的包）" || no "恢复路径仍有 install-existing（违背用户卸载尊重原则）"
echo "$ON" | grep -q "wantDisabled" && echo "$ON" | grep -qE ": 'if ' \+ hasPkg \+ '; then pm enable ' \+ pkg \+ '; fi'" && ok "恢复命令只有 pm enable（不做安装动作）" || no "恢复命令未收敛为纯 pm enable"
echo "$ON" | grep -q "本模块不做安装动作" && ok "未安装包恢复时给出「不复活」提示" || no "缺「不复活」提示文案"
echo "$ON" | grep -q "var readState" && ok "pm 执行后回读真实状态" || no "无状态回读"
echo "$ON" | grep -q 'pm list packages --user 0' && ok "先探测包是否对 user0 可见" || no "无安装探测"
echo "$ON" | grep -q "real !== 'enabled'" && ok "禁用成功判定包含 missing 达标" || no "成功判定未含 missing"
echo "$ON" | grep -q "real === 'enabled'" && ok "恢复成功判定要求真实 enabled" || no "恢复成功判定过宽"
echo "$ON" | grep -q "knownMissing ? 'missing' : 'disabled'" && ok "乐观状态不把未安装包写成 disabled" || no "乐观状态仍会撒谎"
# ---- 需求3：「是否卸载」独立检查项 ----
grep -q "itemMissing: function" $IDX && ok "存在 itemMissing 计数 helper" || no "缺 itemMissing"
grep -q "itemMissingText: function" $IDX && ok "存在 itemMissingText 文案 helper" || no "缺 itemMissingText"
grep -q "subMissingText: function" $IDX && ok "存在 subMissingText（一级汇总）" || no "缺 subMissingText"
grep -q "itemHint: function" $IDX && ok "存在 itemHint（卸载态优先于未优化）" || no "缺 itemHint"
grep -q "subHint: function" $IDX && ok "存在 subHint（一级提示）" || no "缺 subHint"
HC=$(grep -c 'itemHint(item)' $IDX); [ "$HC" -ge 5 ] && ok "模板 $HC 处改用 itemHint（含二级/三级）" || no "itemHint 模板处数=$HC（应>=5）"
grep -q 'subHint(sub)' $IDX && ok "一级分组也改用 subHint" || no "一级未用 subHint"
! grep -q 'v-if="!state\[item.key\].enabled" class="opt-hint"' $IDX && ok "旧硬编码「未优化」span 已全部替换" || no "仍有旧硬编码未优化 span"
grep -q 'v-else-if="!pkgStateDisabled(item.key, p)" class="opt-hint">未优化' $IDX && ok "三级（逐包行）仍保留「未优化」提示" || no "三级未优化提示被误删"
# ---- 需求4：全局搜索加入 屏幕服务 ----
node -e "
const fs=require('fs');const h=fs.readFileSync('$FEAT','utf8');
const s=h.indexOf('var FEATURES = ['),e=h.indexOf('\n];',s);
const F=eval('('+h.slice(s,e+3).replace(/^var FEATURES = /,'').replace(/;\s*$/,'')+')');
let it=null,grp=null;
F.forEach(g=>(g.items||[]).forEach(i=>{ if(i.key==='disable_quick_search'){it=i;grp=g;} }));
if(!it){console.error('缺 disable_quick_search');process.exit(1);}
const bad=[];
if(!it.pkgs||it.pkgs.length!==1||it.pkgs[0]!=='com.heytap.quicksearchbox')bad.push('pkgs');
if(it.subGroup!=='屏幕服务')bad.push('subGroup');
if(it.subGroupKey!=='disable_screen_services')bad.push('subGroupKey');
if(!/com\.heytap\.quicksearchbox:missing/.test(it.verifyCmd||''))bad.push('verifyCmd 缺 missing');
if(!/package:com\.heytap\.quicksearchbox/.test(it.checkCmd||''))bad.push('checkCmd');
if(bad.length){console.error(bad.join(','));process.exit(1);}
process.exit(0);" && ok "FEATURES 含 disable_quick_search（屏幕服务/同源 subGroupKey/三态 verifyCmd）" || no "FEATURES 新项结构不符"
grep -q "^disable_quick_search|com.heytap.quicksearchbox$" $SRC/service.sh && ok "service.sh PKG_TABLE 有 disable_quick_search 行" || no "PKG_TABLE 缺行"
[ "$(grep -c 'disable_quick_search' $SRC/service.sh)" -ge 3 ] && ok "disable_quick_search 已入 ALL_KEYS×2 + KEEP_KEYS" || no "service.sh 引用数=$(grep -c 'disable_quick_search' $SRC/service.sh)"
grep -q "com.heytap.quicksearchbox" $SRC/uninstall.sh && ok "uninstall.sh 回滚清单含新包" || no "uninstall.sh 缺新包"

# ---- 需求3 补充：调试面板/详情 的三态（启用/未启用/未安装）----
IDX2=$SRC/webroot/index.html
PST=$(sed -n '/pkgStateText: function/,/^    },/p' $IDX2)
echo "$PST" | grep -q "s === 'missing') return '未安装'" && ok "详情弹窗 pkgStateText 有「未安装」第三态" || no "pkgStateText 仍缺未安装"
echo "$PST" | grep -q "return '未知';" && ok "pkgStateText 保留未知兜底" || no "pkgStateText 丢了未知兜底"
grep -q "📥 已卸载（" $IDX2 && ok "调试面板有「已卸载」独立状态" || no "调试面板缺已卸载状态"
grep -q "另有未安装 " $IDX2 && ok "调试面板部分卸载显示 n/N" || no "缺部分卸载提示"
grep -q "INSTALL:" $IDX2 && ok "调试面板新增 INSTALL 逐包检查行" || no "缺 INSTALL 检查行"
grep -q "= 未安装'" $IDX2 && ok "INSTALL 行逐包标注未安装" || no "INSTALL 行未标未安装"
grep -q "| install: " $IDX2 && ok "copyDebugInfo 导出含安装态" || no "copyDebugInfo 未含安装态"
node -e "const h=require('fs').readFileSync('$IDX2','utf8');const a=h.indexOf('📥 已卸载');const b=h.indexOf('statusText = st.enabled ?');process.exit(a>0&&b>a?0:1);" && ok "三态判定顺序：卸载态先于二值兜底" || no "状态文案顺序错误";

echo "═══ F10. 加载进度条不动（v2.3.18）═══"
IDX3=$SRC/webroot/index.html
grep -q '<mdui-linear-progress :max="100" :value="progress"' $IDX3 && ok "linear-progress 显式声明 max=100" || no "缺 max=100"
grep -q '<mdui-linear-progress :value="progress"' $IDX3 && no "仍存在无 max 的 progress 绑定（会打满钉死）" || ok "无裸 :value=\"progress\" 绑定"
grep -q '<mdui-linear-progress' $IDX3 && ok "进度条元素存在" || no "进度条元素丢失"
# 公式复刻：mdui render = value / Math.max(max ?? value, value) * 100
node -e "
const w=(v,m)=>v/Math.max(m??v,v)*100;
const ok=[0,1,40,50,99,100].every(p=>Math.abs(w(p,100)-p)<1e-9);
const oldBuggy=w(40,1)===100;
process.exit((ok&&oldBuggy)?0:1);" && ok "公式复刻：max=100 时 width==progress；旧 max=1 确会打满" || no "进度条公式复刻不符"
grep -q '{{ progress }}%' $IDX3 && ok "百分比数字与条同量纲(progress 0..100)" || no "数字标签丢失"

echo "═══ F11. UI 四项修复（v2.3.18）═══"
IDX4=$SRC/webroot/index.html
# L2 之后：CSS 断言走 $CSS_ALL（分层文件），模板/JS 断言仍走 index.html

# ---- #2 系统控制与日志(原守护进程)1-7 / 性能优化3项 / 健康服务 的字体与折叠头(.agg-header)统一 ----
grep -q 'part(headline){font-size:15px;font-weight:500;line-height:1.3;color:rgb(var(--mdui-color-on-surface))}' $CSS_ALL \
  && ok "【#2】list-item headline 钉为 15px/500/on-surface" || no "【#2】list-item headline 排版未钉死"
grep -q '^\.agg-title-main{font-size:15px;font-weight:500;color:rgb(var(--mdui-color-on-surface))' $CSS_ALL \
  && ok "【#2】agg-title-main 同为 15px/500/on-surface（color 已包 rgb）" || no "【#2】agg-title-main 不匹配或 color 仍是裸 var"
grep -q 'part(description){font-size:12px;font-weight:400' $CSS_ALL \
  && ok "【#2】副标题 12px/400 显式钉死" || no "【#2】副标题未显式钉死"
node -e '
const fs=require("fs");
const h=process.argv.slice(1).map(f=>fs.readFileSync(f,"utf8")).join("\n");
const g=s=>{const a=(s||"").match(/font-size:[^;]+/),b=(s||"").match(/font-weight:[^;]+/),c=(s||"").match(/color:[^;]+/);
            return [a&&a[0],b&&b[0],c&&c[0]].map(x=>(x||"").replace(/\s/g,"")).join("|");};
const hl=(h.match(/part\(headline\)\{([^}]*)\}/)||[])[1];
const ag=(h.match(/\.agg-title-main\{([^}]*)\}/)||[])[1];
const A=g(hl),B=g(ag);
process.exit((hl&&ag&&A===B&&A.indexOf("rgb(var(")>=0)?0:1);' $CSS_ALL \
  && ok "【#2】两条路径标题的字号/字重/颜色三要素逐字相同" || no "【#2】标题三要素仍不一致"

# ---- #3 遥测警告文字顶出琥珀色框 ----
grep -q '^\.agg-dep-warn>span{[^}]*min-width:0' $CSS_ALL \
  && ok "【#3】警告 span 有 min-width:0（flex item 允许收缩）" || no "【#3】缺 min-width:0"
grep -q '^\.agg-dep-warn>span{[^}]*overflow-wrap:anywhere' $CSS_ALL \
  && ok "【#3】警告 span 强制断词 overflow-wrap:anywhere" || no "【#3】缺 overflow-wrap:anywhere"
grep -q '^\.agg-dep-warn{[^}]*white-space:normal' $CSS_ALL \
  && ok "【#3】警告容器 white-space:normal" || no "【#3】容器缺 white-space:normal"
node -e '
const fs=require("fs");
const h=process.argv.slice(1).map(f=>fs.readFileSync(f,"utf8")).join("\n");
const line=h.split("\n").filter(l=>l.indexOf("deps:")>=0&&l.indexOf("mydevices")>=0)[0];
const chain=line?(line.match(/[\w.\/-]{40,}/)||[]):[];
const css=(h.match(/\.agg-dep-warn>span\{[^}]*\}/)||[""])[0];
const fixed=/min-width:0/.test(css)&&/overflow-wrap:anywhere/.test(css);
process.exit((chain.length&&chain[0].length>=40&&fixed)?0:1);' "$IDX4" "$FEAT" $CSS_ALL \
  && ok "【#3】deps 含 ≥40 字符连写 token，且 CSS 具备收缩+断词能力" || no "【#3】溢出根因或修复任一缺失"

# ---- #4a 【v2.3.34 改写】只提示有新版本，不提供下载跳转 ----
#   历史：v2.3.20 曾断言"检查更新彻底移除"。2026-12-13 按用户需求恢复"仅提示"：
#     本地 module.prop 的 versionCode 与远程 update.json 的 versionCode 数值比较；
#     网络/解析失败一律静默（不得把"没连上"报成"已是最新"）；不提供下载地址或跳转。
#   本断言守护新契约，替换旧的"必须没有"断言。
node -e '
const raw=require("fs").readFileSync(process.argv[1],"utf8");
// 先剥离注释再断言：说明性注释里会提到 zipUrl/window.open，不能当代码判据
const h=raw.replace(/<!--[\s\S]*?-->/g,"").replace(/^\s*\/\/.*$/gm,"");
const fetchUpdate=/raw\.githubusercontent\.com[^\n]*update\.json/.test(h)&&/fetch\(UPDATE_JSON_URL/.test(h);
const numeric=/parseInt\(j\s*&&\s*j\.versionCode,\s*10\)/.test(h)&&/rc\s*>\s*self\.moduleVersionCode/.test(h);
// 无下载跳转：不读 zipUrl、不出现 release 下载/标签地址、不 window.open 到 releases
const noJump=!/zipUrl/.test(h)&&!/releases\/download/.test(h)&&!/releases\/tag\//.test(h)&&!/window\.open\([^)]*releases/.test(h);
const silentCatch=/\.catch\(function\(e\)\s*\{[\s\S]{0,400}?addLog\(/.test(h);
if(!fetchUpdate||!numeric||!noJump||!silentCatch){
  process.stderr.write("fetch="+fetchUpdate+" numeric="+numeric+" noJump="+noJump+" silent="+silentCatch+"\n");
  process.exit(1);
}
process.exit(0);' "$IDX4" \
  && ok "【#4a】更新提示：数值比较 + 失败静默 + 无下载跳转" \
  || no "【#4a】更新提示契约不满足"

# ---- #4a2 按钮区留白（承接原 #4a 的「贴标题」回归防护）----
#   【v2.3.34 改写 · 第二版】原判据用 saveLog 按钮当锚点，saveLog 已移回日志页，
#   日志页卡头是 log-crt-header，lastIndexOf 返回 -1 → 断言假红（301/1 实测）。
#   改为遍历关于页每张卡的卡头：首个 perf-actions 之前若没有任何内容块
#   （about-tips / mdui-list / info-row / v-for / divider / log-box），
#   则该按钮区必须有内联 padding-top>0，否则判「按钮贴标题」。
node -e '
const h=require("fs").readFileSync(process.argv[1],"utf8");
const hdrs=[];let s=0;
while((s=h.indexOf("about-crt-header",s))>=0){hdrs.push(s);s++;}
if(!hdrs.length) process.exit(1);
const SEP=/class="about-tips"|mdui-list|info-row|v-for=|mdui-divider|log-box/;
let checked=0;const bad=[];
hdrs.forEach((pos,k)=>{
  const seg=h.slice(pos, k+1<hdrs.length?hdrs[k+1]:h.length);
  const m=seg.match(/<div class="perf-actions[^"]*"[^>]*>/);
  if(!m) return;
  checked++;
  const between=seg.slice(0,m.index);
  if(SEP.test(between)) return;                 // 中间已有内容块，不贴标题
  const st=(m[0].match(/style="([^"]*)"/)||[,""])[1];
  const mt=st.match(/padding-top:\s*(\d+)px/);
  const mp=st.match(/padding:\s*(\d+)px/);
  const top=mt?parseInt(mt[1],10):(mp?parseInt(mp[1],10):0);
  if(!(top>0)) bad.push("card"+k+":top="+top+" style="+JSON.stringify(st));
});
if(checked<2){process.stderr.write("关于页找到的按钮区只有 "+checked+" 个，判据失效\n");process.exit(1);}
if(bad.length){process.stderr.write(bad.join(" | ")+"\n");process.exit(1);}
process.exit(0);' "$IDX4" \
  && ok "【#4a2】关于页各卡首个按钮区不贴标题（有内容块或顶部留白）" || no "【#4a2】按钮区仍贴标题"

# ---- #4c 【v2.3.34】配置备份：导出带时间戳 + 导入走文件列表 ----
#   语义：① 每次导出写新文件（不覆盖旧备份）；② 导入先 ls 目录再对筛出文件做多文件 stat；
#         ③ 路径白名单正则在「列表解析」与「执行前校验」两处都必须在（防注入/越界）。
node -e '
// v2.3.39：parseImportList 纯函数体已拆到 assets/app-core.js（路径白名单正则在那里），
// 一并读入拼接后再断言
const h=[process.argv[1],process.argv[2]].map(f=>require("fs").readFileSync(f,"utf8")).join("\n");
const tsExport=/\$D\/coloros_optimize_config_\$\(date \+%Y%m%d-%H%M%S\)\.json/.test(h);
const lsDir=/ls -1 \/storage\/emulated\/0\/Download/.test(h);
const statMulti=/stat -c .%Y\|%s\|%n./.test(h);
const oldFixed=/coloros_optimize_config\.json\.tmp/.test(h);
const parser=/parseImportList:\s*function/.test(h);
const guardN=h.split("[A-Za-z0-9._-]+\\.json").length-1;
// 一级展示：列表必须直接渲染在卡片里（v-for），且不得再有弹窗开关
const inlineList=/v-for="f in importList"/.test(h);
const noDialog=!/:open="importOpen"/.test(h)&&!/@closed="importOpen=false"/.test(h);
const refreshBtn=/@click="refreshImportList\(\)"/.test(h);
if(!tsExport||!lsDir||!statMulti||oldFixed||!parser||guardN!==2||!inlineList||!noDialog||!refreshBtn){
  process.stderr.write("ts="+tsExport+" ls="+lsDir+" stat="+statMulti+" oldFixed="+oldFixed+" parser="+parser+" guardN="+guardN+" inline="+inlineList+" noDialog="+noDialog+" btn="+refreshBtn+"\n");
  process.exit(1);
}
process.exit(0);' "$IDX4" "$CORE" \
  && ok "【#4c】导出带时间戳 + 备份列表一级展示（ls+stat，无弹窗）+ 路径白名单两处校验" || no "【#4c】配置备份契约不满足"

# ---- #4d 【v2.3.35】三份说明按页面拆开，内容归属不得串台 ----
#   事故背景：备份说明里混了「开关颜色图例 / 展开聚合项」——那是优化项页的语义，
#   而「黄色=状态不一致」属于日志页，用户在关于页看到这段会找不到对应入口。
#   判据（按弹窗切片，不是全文 grep，避免「同类词出现在别处」的假绿）：
#     ① 备份说明（tipsOpen）只讲导出/导入/时间戳，不得出现「主色」「聚合项」；
#     ② 优化项页说明（guideOpen）必须有「主色」「聚合项」「config.json」；
#     ③ 日志页说明（logTipsOpen）必须覆盖 调试/保存/清空 三件事；
#     ④ 三个入口按钮与三个 data 开关都要存在（否则弹窗永远打不开/关不掉）。
node -e '
const h=require("fs").readFileSync(process.argv[1],"utf8");
function dlg(name){
  const k=h.indexOf(":open=\""+name+"\"");
  if(k<0) return null;
  const e=h.indexOf("</mdui-dialog>",k);
  return e<0?null:h.slice(k,e);
}
const bad=[];
const backup=dlg("tipsOpen"), guide=dlg("guideOpen"), logt=dlg("logTipsOpen");
if(!backup) bad.push("缺 tipsOpen 弹窗");
else{
  if(!/coloros_optimize_config_YYYYMMDD-HHMMSS/.test(backup)) bad.push("备份说明缺时间戳文件名");
  if(!/导入/.test(backup)) bad.push("备份说明缺导入说明");
  if(/主色/.test(backup)) bad.push("备份说明串入「开关颜色图例」(属优化项页)");
  if(/聚合项/.test(backup)) bad.push("备份说明串入「聚合项」(属优化项页)");
}
if(!guide) bad.push("缺 guideOpen 弹窗");
else{
  if(!/主色/.test(guide)) bad.push("使用说明缺开关颜色图例");
  if(!/聚合项/.test(guide)) bad.push("使用说明缺聚合项说明");
  if(!/config\.json/.test(guide)) bad.push("使用说明缺 config.json 落点");
}
if(!logt) bad.push("缺 logTipsOpen 弹窗");
else{
  ["调试","保存","清空"].forEach(function(w){ if(logt.indexOf(w)<0) bad.push("日志说明缺「"+w+"」"); });
}
[["tipsOpen=true","备份说明按钮"],["guideOpen=true","优化项页使用说明按钮"],["logTipsOpen=true","日志页说明按钮"],
 ["guideOpen: false","guideOpen 数据开关"],["logTipsOpen: false","logTipsOpen 数据开关"]]
  .forEach(function(p){ if(h.indexOf(p[0])<0) bad.push("缺 "+p[1]); });
if(bad.length){process.stderr.write(bad.join(" | ")+"\n");process.exit(1);}
process.exit(0);' "$IDX4" \
  && ok "【#4d】三份说明按页面拆分（备份/优化项/日志）且入口与开关齐备" || no "【#4d】说明内容归属串台或缺入口"

# ---- #4e 【v2.3.35】个人卡：按钮行已删除，改为「头像+昵称+bio」整块可点 ----
#   经过两版：第一版加「酷安主页」并排成对，用户仍觉得丑 → 最终要求把两个按钮都删掉，
#   改成点圈住的整块区域跳 GitHub。本断言锁定最终形态，防止按钮行被重新加回来。
#   判据：① 按钮行与酷安方法彻底不存在；② 热区绑定 openGithub 且支持键盘 Enter；
#         ③ 热区切片确实包住头像/昵称/bio；④ 目标地址仍是仓库。
node -e '
const h=require("fs").readFileSync(process.argv[1],"utf8");
const bad=[];
if(/class="gh-links"/.test(h)) bad.push("个人卡按钮行仍在（应已删除）");
if(h.indexOf("openCoolapk")>=0) bad.push("openCoolapk 方法/入口残留");
const m=h.match(/<div class="gh-profile-hit"[^>]*>/);
if(!m) bad.push("缺 .gh-profile-hit 热区");
else{
  if(m[0].indexOf("@click=\"openGithub()\"")<0) bad.push("热区未绑定 openGithub");
  if(!/keydown\.enter/.test(m[0])) bad.push("热区缺键盘 Enter 支持");
}
const s=h.indexOf("class=\"gh-profile-hit\"");
// 按 div 嵌套深度切出热区本体（不能用 indexOf("gh-cmd") 当右边界：
// 把 bio 挪到热区外、只要它仍在 gh-cmd 之前就会被误判成"已包住"——实测漏检过一次）
function divAt(start){
  let i=h.indexOf(">", start)+1, depth=1;
  while(i<h.length && depth>0){
    const o=h.indexOf("<div", i), c=h.indexOf("</div>", i);
    if(c<0) return null;
    if(o>=0 && o<c){ depth++; i=o+4; } else { depth--; i=c+6; }
  }
  return depth===0 ? h.slice(start, i) : null;
}
const box=s<0?null:divAt(h.lastIndexOf("<", s));
if(!box) bad.push("热区无法切分（div 未闭合？）");
else ["gh-avatar-wrap","gh-name","gh-bio"].forEach(function(c){ if(box.indexOf(c)<0) bad.push("热区未包住 "+c); });
const g=h.match(/openGithub:\s*function\s*\(\)\s*\{[^}]*\}/);
if(!g||g[0].indexOf("https://github.com/starlifezzz/Logd_Disabler_ColorOS16")<0) bad.push("openGithub 地址异常");
if(bad.length){process.stderr.write(bad.join(" | ")+"\n");process.exit(1);}
process.exit(0);' "$IDX4" \
  && ok "【#4e】个人卡按钮行已删，头像+昵称+bio 整块跳 GitHub（含键盘 Enter）" || no "【#4e】个人卡入口形态不符合约定"

# ---- #4f 【v2.3.35】健康自检：换掉恒真计数行，改查 config 完整性 + 脚本执行位 ----
#   背景：原第 4 行「当前禁用包」永远 ok:true，只显示数字不产生结论；真正出过事的三类里
#   （config.json 被写坏 → service.sh 每开机静默失效、脚本丢执行位 → 静默不跑）一项都没查。
#   判据：① 命令里必须有 cfg / shx 两项判定与三个启动脚本名；
#         ② 不得再出现 pm 列举禁用包（慢且无结论）；③ 行数据里不得残留 key: 'dis'。
node -e '
const h=require("fs").readFileSync(process.argv[1],"utf8");
const a=h.indexOf("runHealth: function()");
if(a<0){process.stderr.write("找不到 runHealth\n");process.exit(1);}
const seg=h.slice(a, h.indexOf("// ---------- OPT-5", a)>0?h.indexOf("// ---------- OPT-5", a):a+9000);
const bad=[];
if(seg.indexOf("echo \"cfg|$CFG\"")<0) bad.push("缺 config 完整性判定");
if(seg.indexOf("echo \"shx|$SHX\"")<0) bad.push("缺脚本执行位判定");
["service.sh","post-fs-data.sh","boot-completed.sh"].forEach(function(s){ if(seg.indexOf(s)<0) bad.push("未检查 "+s); });
if(seg.indexOf("pm list packages -d")>=0) bad.push("仍在用 pm 列举禁用包（无结论且增开销）");
if(/key:\s*.dis./.test(seg)) bad.push("残留 key: dis 的计数行");
if(seg.indexOf("\/data\/adb\/coloros_optimize\/config.json")<0) bad.push("config 路径不对");
if(bad.length){process.stderr.write(bad.join(" | ")+"\n");process.exit(1);}
process.exit(0);' "$IDX4" \
  && ok "【#4f】健康自检查 config 完整性 + 脚本执行位，已去掉恒真计数行" || no "【#4f】健康自检契约不满足"

# ---- #4g 【v2.3.35】性能表：表头不再塞时间戳，行必须能单行 ----
#   事故：竖屏 4 列只有 ~297px，两列表头「2026-12-11」各占 ~80px，首列被压到 2 字宽
#   → 「内存占用」折成两行（用户截图）。修法=时刻移到表格下方，表头只留「优化前/当前」。
#   判据：① 表头里不得再有 <br> + perf-sub 组合（那是时间戳换行的写法）；
#         ② 必须存在 .perf-note-time 且用 perf-sub 渲染 before/after 的时刻；
#         ③ 首列与末列必须有 nowrap（否则 overflow-wrap:anywhere 又会把标签折断）。
node -e '
const fs=require("fs");
const h=fs.readFileSync(process.argv[1],"utf8");
const css=fs.readFileSync(process.argv[2],"utf8");
const bad=[];
if(/<th[^>]*>[^<]*<br>\s*<span class="perf-sub">/.test(h)) bad.push("表头仍用 <br>+perf-sub 放时间戳");
if(h.indexOf("perf-note-time")<0) bad.push("缺 .perf-note-time 时刻行");
if(!/class="perf-sub">\{\{ perfState\.(before|after)\.time \}\}/.test(h)) bad.push("时刻行未渲染 before/after 时间");
if(!/\.perf-table (th|td):first-child[^{]*\{[^}]*white-space:nowrap/.test(css)) bad.push("首列缺 nowrap");
if(!/\.perf-table td:last-child[^{]*\{[^}]*white-space:nowrap/.test(css)) bad.push("末列缺 nowrap");
if(bad.length){process.stderr.write(bad.join(" | ")+"\n");process.exit(1);}
process.exit(0);' "$IDX4" "$CSS_PAGES" \
  && ok "【#4g】性能表时刻移出表头 + 首/末列不折行" || no "【#4g】性能表仍会折行"

# ---- #4h 【v2.3.35】健康自检行：通过态只留 PASS，失败原因短词 ----
#   事故：真机截图「配置/脚本PASS · config 完整 / 脚本 3/3 可执…」——值列是 nowrap+ellipsis，
#   超宽时 space-between 没有余量可分配，值直接贴到标签上，再被省略号吃掉。
#   判据：① 五行的通过态都不得再拼接细节串（一旦拼了就必然超宽）；
#         ② 合并行（配置/脚本）的失败原因必须用 / 连接而不是 · ，否则两项同时坏时过长；
#         ③ 旧的长文案（服务 stopped / 影响音频 / bind 可能未生效）不得回来。
node -e '
const fs=require("fs");
const h=fs.readFileSync(process.argv[1],"utf8");
const q=String.fromCharCode(39);
const a=h.indexOf("var lp = kv.logd.split"), b=h.indexOf("self.healthRows = rows;");
const bad=[];
if(a<0||b<a){process.stderr.write("切不到 health 行源码\n");process.exit(1);}
// 先剔掉注释行：修好之后注释里会保留旧文案作对照（"否则又会变成 PASS · config 完整"），
// 不剔会把文档当成回归（实测第一版就这么假红过一次）。
const seg=h.slice(a,b).split("\n").filter(function(l){return !/^\s*\/\//.test(l);}).join("\n");
["+ "+q+" · 服务 "+q, "+ "+q+" · 未挂载"+q, "（bind 可能未生效", "（会影响音频）", "config 完整", "3/3 可执行"].forEach(function(t){
  if(seg.indexOf(t)>=0) bad.push("旧长文案回来：" + t);
});
if(seg.indexOf("why.join("+q+"/"+q+")")<0) bad.push("失败原因未用 / 连接");
if(!/text:\s*logdOk\s*\?/.test(seg)) bad.push("logd 行未改成 PASS 直出");
if(!/text:\s*binOk\s*\?/.test(seg)) bad.push("二进制行未改成 PASS 直出");
if(!/text:\s*mmOk\s*\?/.test(seg)) bad.push("mediametrics 行未改成 PASS 直出");
if(!/text:\s*erOk\s*\?/.test(seg)) bad.push("ERROR 行未改成 PASS 直出");
if(bad.length){process.stderr.write(bad.join(" | ")+"\n");process.exit(1);}
process.exit(0);' "$IDX4" \
  && ok "【#4h】健康自检行通过态只留 PASS，失败原因短词" || no "【#4h】健康自检行文案仍会贴字/超宽"

# ---- #4i 【v2.3.35】关于页键值行必须有最小间距 ----
#   只有 nowrap+ellipsis 而没有 gap 时，内容超宽会让值列贴到标签上（无法只靠 space-between 兜底）。
node -e '
const fs=require("fs");
const css=fs.readFileSync(process.argv[1],"utf8");
const m=css.match(/\.about-info-retro \.info-row\s*\{[^}]*\}/);
if(!m){process.stderr.write("缺 .about-info-retro .info-row{...} 规则（值列间距丢失）\n");process.exit(1);}
if(!/gap:\s*\d+px/.test(m[0])){process.stderr.write("键值行缺 gap（值列会贴标签）\n");process.exit(1);}
process.exit(0);' "$CSS_PAGES" \
  && ok "【#4i】关于页键值行有最小间距" || no "【#4i】键值行缺最小间距"

# ---- #4j 【v2.3.35】个人卡霓虹动态渐变：名字流光 + 光环呼吸，且尊重「移除动画」 ----
#   需求：圈住的「头像 + 昵称」要"动态"的霓虹渐变，而不是一张静态渐变图。
#   判据：① .gh-name 必须是 200% 宽的渐变 + background-position 位移动画（无位移 = 只是换了张静态图）；
#         ② 光晕 ::before 除旋转外还要有透明度呼吸（纯旋转在截图上根本看不出在动）；
#         ③ 必须有 @media (prefers-reduced-motion: reduce) 且把这几处动画置 none
#            （用 paused 会把流光冻结在纯色相位，名字会像坏掉）。
node -e '
const fs=require("fs");
const css=fs.readFileSync(process.argv[1],"utf8");
const bad=[];
function rule(sel){
  const i=css.indexOf(sel+"{");
  if(i<0) return null;
  return css.slice(i, css.indexOf("}", i)+1);
}
const name=rule("[data-theme=\"crt\"] .gh-name");
if(!name) bad.push("缺 .gh-name 规则");
else{
  if(!/background-size:\s*200%/.test(name)) bad.push(".gh-name 渐变未拉宽到 200%（流光没有行程）");
  if(!/animation:\s*gh-neon-flow/.test(name)) bad.push(".gh-name 缺流光动画");
  if(!/background-clip:\s*text/.test(name)) bad.push(".gh-name 未按文字裁剪渐变");
}
if(!/@keyframes gh-neon-flow\{[^}]*background-position/.test(css)) bad.push("缺 gh-neon-flow 关键帧（必须动 background-position）");
const halo=rule("[data-theme=\"crt\"] .gh-avatar-wrap::before");
if(!halo) bad.push("缺光晕规则");
else{
  if(!/gh-rotate/.test(halo)) bad.push("光晕缺旋转");
  if(!/gh-halo/.test(halo)) bad.push("光晕缺呼吸（只旋转看不出在动）");
}
if(!/@keyframes gh-halo\{[^}]*opacity/.test(css)) bad.push("缺 gh-halo 关键帧");
const rm=css.indexOf("@media (prefers-reduced-motion: reduce)");
if(rm<0) bad.push("缺 prefers-reduced-motion 兜底");
else{
  const blk=css.slice(rm, css.indexOf("}", rm));
  [".gh-name",".gh-avatar-wrap::before",".gh-avatar-wrap::after"].forEach(function(sel){
    if(blk.indexOf(sel)<0) bad.push("移除动画时未停掉 " + sel);
  });
  if(!/animation:\s*none/.test(blk)) bad.push("移除动画块内没有 animation:none");
}
if(bad.length){process.stderr.write(bad.join(" | ")+"\n");process.exit(1);}
process.exit(0);' "$CSS_THEME" \
  && ok "【#4j】个人卡霓虹渐变是动的（名字流光 + 光环呼吸 + 尊重移除动画）" || no "【#4j】个人卡霓虹仍是静态渐变"

# ---- #4k 【v2.3.35】个人卡 CRT 栏栅跟着变色（条纹上色 + 色带流动，条纹本身不滚动）----
#   用户要求：背景里的 CRT 扫描线也要跟着霓虹变色。
#   判据：① 条纹不能再是纯黑 rgba(0,0,0,…)（那样永远只是一层灰，变不了色）；
#         ② 必须有第二层水平色带且 background-position 走 200%（= 与昵称同周期流动）；
#         ③ 条纹层的位置在关键帧里固定为 0 0（滚动扫描线会让卡内文字发飘）；
#         ④ 「移除动画」时这层也要停。
node -e '
const fs=require("fs");
const css=fs.readFileSync(process.argv[1],"utf8");
const bad=[];
const i=css.indexOf("[data-theme=\"crt\"] .gh-profile::before{");
if(i<0) bad.push("缺 .gh-profile::before 扫描线规则");
else{
  const rule=css.slice(i, css.indexOf("}", i)+1);
  if(/rgba\(0,\s*0,\s*0/.test(rule)) bad.push("条纹仍是纯黑（无法变色）");
  if((rule.match(/gradient\(/g)||[]).length<2) bad.push("缺第二层色带（只有条纹，颜色不会流动）");
  if(!/background-size:\s*auto\s*,\s*200%/.test(rule)) bad.push("色带未拉宽到 200%");
  if(!/animation:\s*gh-scan-flow/.test(rule)) bad.push("缺栏栅变色动画");
}
const kf=css.match(/@keyframes gh-scan-flow\{([\s\S]*?)\n\}/);
if(!kf) bad.push("缺 gh-scan-flow 关键帧");
else{
  // 必须只看 to{}（终态）：from{} 里本来就是 0 0，只匹配 from 会漏掉"条纹也跟着动"（实测漏检一次）
  if(!/to\{background-position:\s*0 0\s*,/.test(kf[1])) bad.push("关键帧没把条纹层钉在 0 0（条纹会滚）");
  if(!/200%/.test(kf[1])) bad.push("关键帧未走满 200%（循环会跳帧）");
}
const rm=css.indexOf("@media (prefers-reduced-motion: reduce)");
if(rm<0) bad.push("缺 prefers-reduced-motion 兜底");
else if(css.slice(rm, css.indexOf("}", rm)).indexOf(".gh-profile::before")<0) bad.push("移除动画时未停掉栏栅层");
if(bad.length){process.stderr.write(bad.join(" | ")+"\n");process.exit(1);}
process.exit(0);' "$CSS_THEME" \
  && ok "【#4k】个人卡 CRT 栏栅已上色且随霓虹流动（条纹不滚动）" || no "【#4k】CRT 栏栅仍是静态灰条纹"

# ---- #4l 【v2.3.35】健康自检「重新自检」按钮右对齐，且与卡内 16px 对齐线一致 ----
#   用户反馈：按钮贴在标签列下方"太丑"。根因是复用了 .perf-actions（左对齐）+ 20px 内边距，
#   而卡内 header / info-row 都是 16px，右缘对不上。改成独立 .health-actions（右对齐 + 16px）。
node -e '
const fs=require("fs");
const h=fs.readFileSync(process.argv[1],"utf8");
const css=fs.readFileSync(process.argv[2],"utf8");
const bad=[];
const i=h.indexOf("健康自检");
const seg=i<0?"":h.slice(i, h.indexOf("</mdui-card>", i));
if(!seg) bad.push("找不到健康自检卡片");
else{
  if(seg.indexOf("class=\"health-actions\"")<0) bad.push("按钮容器未改用 .health-actions");
  if(seg.indexOf("class=\"perf-actions\"")>=0) bad.push("仍在复用 .perf-actions（左对齐）");
  if(/style="padding:0 20px 16px/.test(seg)) bad.push("仍靠行内 20px 内边距凑位");
}
const m=css.match(/\.health-actions\{([^}]*)\}/);
if(!m) bad.push("缺 .health-actions 规则");
else{
  if(!/justify-content:\s*flex-end/.test(m[1])) bad.push(".health-actions 未右对齐");
  if(!/padding:\s*0 16px 16px/.test(m[1])) bad.push(".health-actions 水平内边距不是 16px（与卡内对齐线差 4px）");
}
if(bad.length){process.stderr.write(bad.join(" | ")+"\n");process.exit(1);}
process.exit(0);' "$IDX4" "$CSS_PAGES" \
  && ok "【#4l】健康自检按钮右对齐且与卡内 16px 对齐线一致" || no "【#4l】健康自检按钮位置不对"

# ---- #4b 更新提示框底色/文字色（裸 var() 整条声明被丢弃 → 透明） ----
node -e '
const fs=require("fs");
const h=process.argv.slice(1).map(f=>fs.readFileSync(f,"utf8")).join("\n");
const bad=[];
const t=(h.match(/\.toast\{[\s\S]*?\n\}/)||[])[0];
if(!t) bad.push("缺 .toast 规则");
else if(/background:\s*var\(--mdui-color-/.test(t)) bad.push(".toast 底色仍是裸 var");
else if(!/background:rgb\(var\(--mdui-color-surface-container-high\)\)/.test(t)) bad.push(".toast 底色未用 rgb()");
if(!/^\.toast-info\{background:rgb\(var\(--mdui-color-surface-container-high\)\)\}/m.test(h)) bad.push(".toast-info 底色未修");
if(!/\.toast-msg\{[^}]*color:rgb\(var\(--mdui-color-on-surface\)\)/.test(h)) bad.push(".toast-msg 文字色未修");
if(!/\.toast-sub\{[^}]*color:rgb\(var\(--mdui-color-on-surface-variant\)\)/.test(h)) bad.push(".toast-sub 文字色未修");
if(bad.length){console.error(bad.join("; "));process.exit(1);}
process.exit(0);' $CSS_ALL \
  && ok "【#4b】更新提示框底色 + 文字色全部 rgb(var())" || no "【#4b】提示框配色仍有裸 var"

echo "═══ F12. L2 CSS 分层拆分 ═══"
# 五个分层文件必须存在且非空
for f in app.tokens.css app.base.css app.components.css app.pages.css app.theme.crt.css; do
  [ -s "$AST/$f" ] && ok "分层文件存在且非空：$f" || no "缺分层文件：$f"
done
# index.html 不得再残留 <style>
grep -q '<style' $IDX4 && no "index.html 仍残留 <style> 块" || ok "index.html 已无 <style> 块"
# 5 条 <link> 必须齐全且顺序正确
node -e '
const h=require("fs").readFileSync(process.argv[1],"utf8");
const order=["app.tokens.css","app.base.css","app.components.css","app.pages.css","app.theme.crt.css"];
const idx=order.map(n=>h.indexOf("./assets/"+n));
if(idx.some(i=>i<0)){console.error("缺 link:",order.filter((n,i)=>idx[i]<0).join(","));process.exit(1);}
const sorted=[...idx].every((v,i)=>i===0||v>idx[i-1]);
if(!sorted){console.error("link 顺序错误:",idx.join(","));process.exit(1);}
process.exit(0);' "$IDX4" \
  && ok "5 条 <link> 齐全且顺序 tokens→base→components→pages→theme" || no "link 缺失或顺序错误"
# 分层后不得丢失任何类选择器（拆分时已做过一次逐字等价校验，L1/L3 会合法改写内容）
node -e '
const fs=require("fs");
const prev=fs.readFileSync(process.argv[1],"utf8");
const om=prev.match(/<style[^>]*>([\s\S]*?)<\/style>/);
if(!om){console.error("拿不到拆分前快照");process.exit(1);}
const origCls=new Set((om[1].match(/\.[a-z][\w-]*/gi)||[]));
let have=new Set();
for(const f of process.argv.slice(2)) have=have.union(new Set((fs.readFileSync(f,"utf8").match(/\.[a-z][\w-]*/gi)||[])));
const lost=[...origCls].filter(c=>!have.has(c));
if(lost.length){console.error("丢失类选择器("+lost.length+"):",lost.join(" "));process.exit(1);}
process.exit(0);' "$CI/prev_index.html" $CSS_BASE $CSS_COMP $CSS_PAGES $CSS_THEME \
  && ok "分层文件保留了拆分前的全部类选择器（无丢失）" || no "分层丢失了类选择器"
# 项目级 token 已落地
grep -q -- '--app-font-mono:' $CSS_TOK && ok "app.tokens.css 含 --app-font-mono" || no "tokens 缺 --app-font-mono"
grep -q -- '--app-font-ui:' $CSS_TOK && ok "app.tokens.css 含 --app-font-ui" || no "tokens 缺 --app-font-ui"
grep -q 'font-family:var(--app-font-ui)' $CSS_BASE && ok "body 字体栈已引用 token（不再硬编码）" || no "body 仍硬编码字体栈"

echo "═══ F13. L1 设计令牌落地 ═══"
# 裸 var(--mdui-color-*) 必须清零（token 值是三元组 → 裸用整条声明失效）
node -e '
const fs=require("fs");
let bad=0,cp=0;
for(const f of process.argv.slice(1)){
  let inC=false;
  fs.readFileSync(f,"utf8").split("\n").forEach((line,i)=>{
    let s=0,k=0,e=line.length;
    if(inC){const c=line.indexOf("*/"); if(c<0) return; inC=false; k=c+2; s=k;}
    while(k<=line.length-2){ if(line.slice(k,k+2)==="/*"){const c=line.indexOf("*/",k+2); if(c<0){e=k;inC=true;break;} k=c+2;continue;} k++; }
    if(e<=s) return;
    const code=line.slice(s,e);
    if(/^\s*--[a-z0-9-]+\s*:\s*var\(/.test(code)){cp++;return;}
    let m;const re=/([a-z-]+)(\s*:\s*)var\((--mdui-color-[a-z0-9-]+)\)/g;
    while((m=re.exec(code))){ if(!m[1].startsWith("--")){console.error("  ✗ "+f+" L"+(i+1)+" "+m[0]);bad++;} }
  });
}
console.error("  合法自定义属性赋值:",cp);
process.exit(bad?1:0);' $CSS_ALL $IDX4 \
  && ok "裸 var(--mdui-color-*) 残留 = 0（47 处已包 rgb()）" || no "仍有裸 var(--mdui-color-*)"
# 防回归：rgb(--mdui-color-x) 这种漏写 var() 的写法 —— rgb() 不接受标识符，同样整条失效
! grep -qE '(rgb|rgba)\(--mdui-color-' $CSS_ALL $IDX4 \
  && ok "无漏写 var() 的 rgb(--mdui-color-…)（该写法同样使声明失效）" || no "存在 rgb(--mdui-color-…) 漏写 var()"
# 字体栈字面量只能存在于 token 定义里
RAW=$(grep -l "JetBrains Mono" $CSS_ALL $IDX4 | grep -v "app.tokens.css" | tr '\n' ' ')
[ -z "$RAW" ] && ok "字体栈字面量只存在于 app.tokens.css 定义处" || no "别处仍硬编码字体栈：$RAW"
grep -q -- "--app-font-mono:" $CSS_TOK && grep -q -- "--app-font-mono-wide:" $CSS_TOK \
  && ok "tokens 含 mono / mono-wide 两个字体栈" || no "tokens 缺字体栈定义"
NC=$(grep -c "var(--app-font-" $CSS_ALL $IDX4 | awk -F: '{s+=$NF} END{print s}')
[ "$NC" -ge 20 ] && ok "token 引用点 $NC 处（>=20）" || no "token 引用点仅 $NC 处"

echo "═══ F14. CRT 主题可切换（v2.3.19）═══"
# 默认主题写在 <html> 上，历史观感零变化
grep -q '<html lang="zh-CN" data-theme="crt">' $IDX4 \
  && ok "html 默认 data-theme=\"crt\"（与历史版本观感一致）" || no "缺少默认 data-theme"
# 防 FOUC：主题脚本必须排在样式表之前
node -e '
const s=require("fs").readFileSync(process.argv[1],"utf8");
const a=s.indexOf("dataset.theme=localStorage.getItem");
const b=s.indexOf("app.tokens.css");
if(a<0){console.error("找不到主题预设脚本");process.exit(1);}
if(b<0){console.error("找不到样式表");process.exit(1);}
process.exit(a<b?0:1);' "$IDX4" \
  && ok "主题预设脚本位于样式表之前（无 FOUC）" || no "主题脚本未在样式表之前执行"
grep -q 'toggleTheme: function' "$IDX4" && ok "含 toggleTheme 方法" || no "缺 toggleTheme 方法"
grep -q "localStorage.setItem('logd_theme'" "$IDX4" && ok "主题写入 localStorage 持久化" || no "主题未持久化"
grep -q '@click="toggleTheme"' "$IDX4" && ok "顶栏有主题切换入口" || no "缺主题切换入口"
grep -q "catch(e){document.documentElement.dataset.theme='crt'}" "$IDX4" \
  && ok "localStorage 不可用时兜底 crt" || no "缺 localStorage 兜底"
# 主题层每条规则必须挂前缀（按选择器逐条校验；@keyframes / @media 是包装层，递归进去查）
# 2026-12-13：原来的实现是「按 } 切块 + 摘掉 @media 前缀文本」，加 reduced-motion 块时
# 报了一次假红；改成摘前缀文本后，@media 内漏写前缀又会被放过（实测 .gh-cursor 去掉前缀仍 rc=0）。
# 现在改为按花括号配对真正递归：@media 体内部逐条选择器校验，@keyframes 例外。
node -e '
const fs=require("fs");
const raw=fs.readFileSync(process.argv[1],"utf8").replace(/\/\*[\s\S]*?\*\//g,"");
const bad=[];
function braceBlock(s,open){let d=0;for(let i=open;i<s.length;i++){if(s[i]==="{")d++;else if(s[i]==="}"){d--;if(d===0)return s.slice(open+1,i);}}return s.slice(open+1);}
function walk(text){
  let i=0;
  while(true){
    const ob=text.indexOf("{",i);
    if(ob<0) return;
    const prelude=text.slice(i,ob).trim();
    const body=braceBlock(text,ob);
    if(!/^@keyframes/.test(prelude)){
      if(/^@(media|supports)/.test(prelude)) walk(body);
      else if(prelude && prelude.charAt(0)!=="@") {
        prelude.split(",").forEach(function(sel){
          sel=sel.trim();
          if(sel && sel.indexOf("data-theme=\"crt\"")<0) bad.push(sel);
        });
      }
    }
    i=ob+1+body.length+1;
  }
}
walk(raw);
if(bad.length){console.error("未挂前缀("+bad.length+"):",bad.join(" | "));process.exit(1);}
process.exit(0);' "$CSS_THEME" \
  && ok "主题层全部规则都带 [data-theme=\"crt\"] 前缀" || no "主题层存在未挂前缀的规则"
grep -q 'html:not(\[data-theme="crt"\]) .gh-crt-lights{display:none}' "$CSS_THEME" \
  && ok "关主题时显式隐藏机箱灯组（不留零宽占位）" || no "缺关主题兜底隐藏"
# 中性基线必须留在非主题层，否则关主题会退化成零样式
grep -q '^\.crt-scanlines{' "$CSS_COMP" && grep -q '^\.progress-crt{' "$CSS_COMP" && grep -q '^\.progress-pct{' "$CSS_COMP" \
  && ok "中性基线(.crt-scanlines/.progress-crt/.progress-pct) 在组件层" || no "中性基线缺失"
grep -q '^\.log-box{' "$CSS_PAGES" && grep -q '^\.perf-table{' "$CSS_PAGES" \
  && ok "日志框/性能表中性基线在页面层" || no "页面层基线缺失"
# 模板上 retro 类必须与基线类成对（成对才可回落）
grep -q 'class="log-box log-box-retro"' "$IDX4" && grep -q 'class="perf-table perf-table-retro"' "$IDX4" \
  && ok "模板 retro 类与基线类成对（log-box / perf-table）" || no "模板 retro 类未成对"

echo "═══ F15. CSS 可被解析器正常解析（防「吞尾」回归）═══"
# 背景：之前 3 处少写一个 )，浏览器在未闭合的函数里会把 } 当普通 token 吃掉，
# 该块永不会结束 → 之后到文件尾的规则整片失效；而 grep 只看文本、文本还在，
# 所以 179 项断言全绿却照样翻车。这里用「括号感知」的解析器复现浏览器行为。
node -e '
const fs=require("fs");
function check(src){
  const s=src.replace(/\/\*[\s\S]*?\*\//g,m=>" ".repeat(m.length));
  const st=[]; const errs=[]; let line=1;
  for(let i=0;i<s.length;i++){ const c=s[i];
    if(c==="\n"){line++;continue;}
    if(c==="(")st.push({t:"(",line});
    else if(c==="{")st.push({t:"{",line});
    else if(c===")"){ if(st.length&&st[st.length-1].t==="(")st.pop(); else errs.push("L"+line+" 多余 )"); }
    else if(c==="}"){ if(!st.length)errs.push("L"+line+" 多余 }");
      else if(st[st.length-1].t==="{")st.pop();
      else errs.push("L"+line+" } 被未闭合 ( 吞掉 → 后续规则整片失效"); }
  }
  st.forEach(x=>errs.push("L"+x.line+" 的 "+x.t+" 未闭合"));
  return errs;
}
let bad=0;
for(const f of process.argv.slice(1)){
  const e=check(fs.readFileSync(f,"utf8"));
  if(e.length){ console.error("  ✗ "+f.split("/").pop()+" → "+e.join("; ")); bad++; }
}
process.exit(bad?1:0);' $CSS_ALL \
  && ok "5 层 CSS 括号配平、无「吞尾」（浏览器可正常解析）" || no "存在会被浏览器吞掉的 CSS"
# 被吞掉的那片规则必须真实存在且可解析（性能页 + 个人页）
node -e '
const fs=require("fs");
function rules(css){
  const s=css.replace(/\/\*[\s\S]*?\*\//g,m=>" ".repeat(m.length));
  const set=new Set(); let i=0;
  while(i<s.length){ const o=s.indexOf("{",i); if(o<0)break;
    const sel=s.slice(i,o).trim(); let d=1,j=o+1;
    while(j<s.length&&d>0){ if(s[j]==="{")d++; else if(s[j]==="}")d--; j++; }
    if(sel&&!sel.startsWith("@")) sel.split(",").forEach(x=>set.add(x.trim().replace(/^\[data-theme="crt"\]\s*/,"")));
    i=j; }
  return set;
}
const set=new Set();
for(const f of process.argv.slice(1)) rules(fs.readFileSync(f,"utf8")).forEach(x=>set.add(x));
const need=[".perf-tips",".perf-actions",".perf-table-wrap",".perf-table",".perf-sub",".perf-note",".perf-empty",
            ".delta-good",".delta-bad",".delta-none",
            ".gh-card",".gh-profile",".gh-avatar-wrap",".gh-avatar",".gh-name",".gh-bio",".gh-cmd",".gh-crt",
            ".tip-row b"];
const miss=need.filter(r=>!set.has(r));
if(miss.length){ console.error("  缺失("+miss.length+"):",miss.join(" ")); process.exit(1); }
process.exit(0);' $CSS_ALL \
  && ok "性能页/个人页被吞的 19 条规则已全部恢复可解析" || no "仍有规则被吞未恢复"

echo "═══ F16. WebUI 页面严格自查（沙箱执行 + 逐项对撞）═══"
# 这是 F1-F15 的补盲：前面大多是 grep 文本匹配，查不出
# 「文本在、但浏览器/Vue 解析时不认」的问题（实测踩过：少一个 ) 就让整片规则作废）。
node "$CI/audit_webui.js" > "$T/aw.out" 2>&1 || true
grep "❌" "$T/aw.out" > "$T/aw.bad" || true
if [ -s "$T/aw.bad" ]; then
  while IFS= read -r l; do no "自查: ${l#*❌ }"; done < "$T/aw.bad"
else
  ok "WebUI 自查通过（Vue绑定/标签配平/class交叉/CSS值/重复规则/孤儿规则）"
fi
AWP=$(grep -c "✅" "$T/aw.out" || true)
[ "$AWP" -ge 6 ] && ok "审查器自身跑出 $AWP 项 ✅（≥6，防止审查器被误删）" || no "审查器输出异常（$AWP 项）"

echo "═══ F17. CRT 开机门禁（gate骨架/三重放行/层级/配色 防回归）═══"
IDX5=$SRC/webroot/index.html
CSSB=$SRC/webroot/assets/app.components.css
# 1) gate 全屏层由 !bootDone 控制：丢了 → 主界面裸奔；失控 true → 永远进不去
grep -q 'class="crt-boot" v-if="!bootDone"' $IDX5 && ok "gate 层存在且 v-if=!bootDone" || no "gate 层丢失或失控"
# 2) z-index 须 ≥3000：guide-overlay=3000、bottom-nav=200，太小会被引导层/底栏盖穿
ZI=$(grep -o 'crt-boot{[^}]*z-index:[0-9]*' $CSSB | grep -o '[0-9]*$' | head -1)
if [ -n "$ZI" ] && [ "$ZI" -ge 3000 ]; then ok "gate z-index=$ZI ≥3000（盖住引导层/底栏）"; else no "gate z-index 不足或缺失 (=$ZI)"; fi
# 3) 放行点 ≥4：正常完成/15s超时/.catch兜底/SKIP，少一个就存在卡死开机画面的路径
NT=$(grep -c 'bootDone = true' $IDX5)
[ "$NT" -ge 4 ] && ok "放行点 ≥4 处 (=$NT)" || no "放行点不足 (=$NT，期望≥4：完成/超时/catch/skip)"
# 4) refreshAll 链尾 .catch 必须兜底放行（否则检测抛错 = 永久卡 gate）
grep -A3 '})\.catch(function(e) {' $IDX5 | grep -q 'bootDone = true' && ok "检测链 .catch 异常兜底放行" || no "缺 .catch 放行兜底"
# 5) 15s 超时强制放行（正常检测约 8s；慢机/卡死兜底）
grep -B3 '}, 15000);' $IDX5 | grep -q 'bootDone = true' && ok "15s 超时强制放行" || no "缺 15s 超时兜底"
# 6) SKIP 按钮与方法配对（防只删一半留下死按钮）
grep -q '@click="skipBoot()"' $IDX5 && grep -q 'skipBoot: function' $IDX5 && ok "SKIP 按钮与 skipBoot 方法配对" || no "SKIP 按钮或方法缺失"
# 7) gate 自绘进度条：mdui 内部色不可控，Symbiote 配色全靠 track/fill
grep -Fq ':style="{ width: progress +' $IDX5 && grep -q 'crt-boot-fill' $CSSB && ok "gate 自绘进度条 track/fill 在位" || no "gate 自绘进度条丢失"
# 8) Symbiote 关键色防回退（屏底紫黑 #0f0918 + Strange Pink #ee8fc4）
grep -q '#0f0918' $CSSB && grep -q '#ee8fc4' $CSSB && ok "Symbiote 紫黑底/Strange Pink 在位" || no "Symbiote 配色被回退"

echo "═══ F18. 三种列表渲染统一为聚合头视觉 + 重启标签不回加 ═══"
IDX6=$SRC/webroot/index.html
# 1) A 单项功能 / B 单包聚合已改用 C 聚合头结构：两容器必须都在（改回 mdui-list-item 必先删容器）
AGPL=$(grep -c 'class="agg-list-plain"' $IDX6)
[ "$AGPL" -ge 2 ] && ok "A/B 聚合头容器 agg-list-plain ×$AGPL" || no "agg-list-plain 丢失 (=$AGPL，疑似改回 list-item)"
# 2) 「重启后生效」标签已删：模板/组件CSS/分层基线三处均不得回加（基线漏改会假红）
RH=$(grep -l 'reboot-hint' $IDX6 $SRC/webroot/assets/app.base.css $SRC/.ci/prev_index.html 2>/dev/null | wc -l)
[ "$RH" -eq 0 ] && ok "reboot-hint 三处均为 0（标签已删不回加）" || no "reboot-hint 回加到 $RH 个文件"

echo "═══ F19. SYSTEM CONFIG 真机信息动态读取（防写死回退）═══"
IDXS=$SRC/webroot/index.html
# 1) 动态绑定在位：模板读 {{ devName }}/{{ devSystem }}，丢了就退回静态显示
grep -q '{{ devName }}' $IDXS && grep -q '{{ devSystem }}' $IDXS && ok "DEVICE/SYSTEM 动态绑定在位" || no "动态绑定丢失（回退静态？）"
# 2) 历史写死值不得回潮（改码时若图省事写回常量即红）
grep -qE '>OnePlus Ace5<|>ColorOS 16<' $IDXS && no "SYSTEM CONFIG 出现写死设备值" || ok "无写死设备值"
# 3) getprop 读取链 + 10 机型映射表（映射被清则未知型号显示成 brand+model）
grep -q 'echo "model=\$(getprop ro.product.model)"' $IDXS && grep -q 'PKG110' $IDXS && ok "getprop 读取链 + 机型映射表在位" || no "读取链或映射表丢失"

echo "═══ F20. 去温控补刀/回滚链防删 + 白名单同源 + onservices 豁免 ═══"
BCC=$SRC/boot-completed.sh
# 1) 第三读者在位：缺失 → 开机回写窗口（实测 zone 31→12）无人补禁，回归必现
grep -q 'disable_thermal_control' "$BCC" && ok "boot-completed 第三读者在位（disable_thermal_control 判定）" || no "boot-completed 缺 disable_thermal_control（补刀块被删？）"
# 2) 补刀时序：自带 sleep 20 天然晚于 8c 与 boot_completed 触发（删掉即失去窗口保护）
grep -q 'sleep 20' "$BCC" && ok "补刀时序 sleep 20 在位" || no "补刀 sleep 20 丢失"
# 3) 补刀动作：zone 禁用 / cooling 清零 / 落盘标记 三件套
grep -qF 'echo disabled > "$z/mode"' "$BCC" && grep -qF 'thermal_zone*' "$BCC" && ok "补刀 zone 禁用循环在位" || no "补刀 zone 禁用循环丢失"
grep -qF 'echo 0 > "$c/cur_state"' "$BCC" && grep -qF 'cooling_device*' "$BCC" && ok "补刀 cooling 清零循环在位" || no "补刀 cooling 清零循环丢失"
grep -qF 'boot_completed 补刀' "$BCC" && ok "补刀落盘日志标记在位" || no "补刀日志标记丢失"
# 4) 三读者同一 config 路径（漂移 → 各读各的、判定分裂；xmap3 只管 service↔pfs，这里补 boot-completed）
# 【v2.3.39】CONFIG 定义统一在 lib/common.sh（: "${CONFIG:=...}"）；三脚本只 source，不得各自硬编码副本
SC=$(grep -m1 'CONFIG:=' $COMMON | sed 's/.*CONFIG:=//;s/}.*//')
NCONF=$(grep -c 'CONFIG:=' $COMMON)
NCPY=$(grep -n 'coloros_optimize/config.json' $SRC/service.sh $SRC/post-fs-data.sh $SRC/boot-completed.sh 2>/dev/null \
  | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' | wc -l | tr -d ' ')
if [ -n "$SC" ] && [ "$NCONF" = "1" ] && [ "$NCPY" = "0" ] \
   && grep -q '\. "$MODDIR/lib/common.sh"' $SRC/service.sh \
   && grep -q '\. "$MODDIR/lib/common.sh"' $SRC/post-fs-data.sh \
   && grep -q '\. "$MODDIR/lib/common.sh"' "$BCC"; then ok "三读者同路径（lib/common.sh 单一来源，三脚本无硬编码副本）: $SC"
else no "config 路径分裂或未 source lib/common.sh: common=[$SC] ncpy=$NCPY"; fi
# 5) zone 白名单三处同源：钉死基准串（单点漂移/删除/三处同步改动一律红 → 改白名单须同步改本锚，属有意设计）
ZARM='cpu-*|cpuss-*|gpuss-*|shell_front|shell_frame|shell_back|skin-msm-therm)'
zget(){ grep -m1 'cpu-\*|cpuss-\*' "$1" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'; }
zbad=""
for zf in service.sh boot-completed.sh uninstall.sh; do
  [ "$(zget "$SRC/$zf")" = "$ZARM" ] || zbad="$zbad $zf"
done
[ -z "$zbad" ] && ok "zone 白名单三文件 == 基准串" || no "zone 白名单漂移/缺失:$zbad"
# 6) cooling 白名单两处同源（uninstall 按快照逐点回写、无白名单，故只比 service/boot-completed）
CARMA='cpufreq-*|cpu-cluster*|cpu-hotplug*|pause-cpu*|thermal-pause-*|thermal-cluster-*|gpu|gpu-dump-skip-cdev|devfreq-*|panel0-backlight|display-fps|ddr-cdev)'
cget(){ grep -m1 'cpufreq-\*|cpu-cluster\*' "$1" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'; }
cbad=""
for cf in service.sh boot-completed.sh; do
  [ "$(cget "$SRC/$cf")" = "$CARMA" ] || cbad="$cbad $cf"
done
[ -z "$cbad" ] && ok "cooling 白名单两文件 == 基准串" || no "cooling 白名单漂移/缺失:$cbad"
# 7) uninstall 4b 回滚链三件套（卸载后温控必须复原）
grep -qF 'echo enabled > "$z/mode"' $SRC/uninstall.sh && ok "uninstall 4b zone→enabled 在位" || no "uninstall zone 回写丢失"
grep -qF 'thermal_cooling_snapshot.txt' $SRC/uninstall.sh && ok "uninstall 冷却快照回写在位" || no "uninstall 冷却快照回写丢失"
grep -qF 'setprop persist.sys.oiface.enable "$(cat' $SRC/uninstall.sh && ok "uninstall oiface 原值回写在位" || no "uninstall oiface 回写丢失"
# 8) onservices 豁免：pkill 目标撞开机自启保留表者必须在豁免声明行点名（空提取=报错不放行，防 0 vs 0 假通过）
EX=$SRC/reference/onservices.txt
if [ ! -f "$EX" ]; then
  no "缺 reference/onservices.txt（豁免检查无法执行）"
else
  TG=$(grep -hoE 'KILL_LIST="[^"]+"' $SRC/service.sh | head -1 | sed 's/KILL_LIST="//;s/"//')
  TG="$TG $(grep -hoE 'for dcproc in [^;]+' $SRC/service.sh | sed 's/for dcproc in //')"
  TG=$(echo $TG)
  if [ -z "$TG" ]; then
    no "pkill 目标提取失败（KILL_LIST/dcproc 格式漂移？）"
  else
    XB=""
    for tn in $TG; do
      if grep -qw "$tn" "$EX"; then
        grep '豁免' $SRC/service.sh | grep -qw "$tn" || XB="$XB $tn"
      fi
    done
    if [ -z "$XB" ]; then ok "onservices 撞表 pkill 目标均已在豁免声明点名"
    else no "onservices 撞表但豁免声明未点名:$XB"; fi
  fi
fi

echo "═══ F20b. 去温控档③（Oplus 档位表中和）防回退 ═══"
PFD=$SRC/post-fs-data.sh
# 1) 档③ 主体在位：目标路径 + 默认档位（默认 9 = 保留 10+ 高温安全档；改成别的值须同步改本锚）
#    N=7 实测：皮肤 56.4°C 即进 gear8 掉 L2（日常游戏常态触碰），故放宽到 9。
grep -qF 'THERMAL_XML="/odm/etc/temperature_profile/sys_thermal_control_config.xml"' "$PFD" && ok "档③ 目标 XML 路径在位" || no "档③ 目标 XML 路径丢失/漂移"
grep -qF 'THERMAL_NEUTRAL_MAX_GEAR=9' "$PFD" && ok "档③ 默认中和档位 = 9（保留 10+ 安全档）" || no "档③ 默认档位不是 9（安全语义变了，须同步改本断言）"
# 2) 变换作用域 = 全部 gear_config 块（globalPolicy + specificScene 场景表）。
#    v2.3.36 起有意扩展到 specificScene：场景表（微信/QQ 等）在 tempGear<=N 也写 cpu=3/5，同样压制频率；
#    高温档（tempGear>N）一律不动，安全语义不变。
grep -qF 'if ($0 ~ /<gear_config/) {' "$PFD" && ok "档③ 作用域覆盖全部 gear_config 块（含 specificScene）" || no "档③ 作用域收缩（场景表不再中和）"
grep -qF '/<\/globalPolicy>/ {depth--}' "$PFD" && no "档③ 残留 globalPolicy 深度门（场景表被排除在外）" || ok "档③ 无 globalPolicy 深度门（全块生效）"
grep -qF 'gsub(/cpu="[0-9-]+"/, "cpu=\"-1\"")' "$PFD" && grep -qF 'gsub(/gpu="[0-9-]+"/, "gpu=\"-1\"")' "$PFD" && ok "档③ 仅改 cpu/gpu 两字段" || no "档③ cpu/gpu 改写丢失或字段漂移"
# 3) 校验链四件套（缺任一 → 生成坏表也可能被挂上去）
grep -qF '_tgc2' "$PFD" && grep -qF '_tneg2' "$PFD" && ok "档③ 条数+中和数双校验在位" || no "档③ 校验变量丢失（坏表可能被挂载）"
grep -qF "</thermalPolicyConfigItem>" "$PFD" && ok "档③ 结构闭合标签校验在位" || no "档③ 闭合标签校验丢失（尾部截断放行）"
grep -qF "</specificScene>" "$PFD" && ok "档③ specificScene 闭合标签校验在位" || no "档③ 场景段截断无从发现（扩域后新风险）"
grep -qF '跳过 bind' "$PFD" && ok "档③ fail-safe 分支在位（失败即跳过、不动原表）" || no "档③ fail-safe 分支丢失"
# 4) 绝不直接改写原表（bind 才可回滚；写成重定向=不可逆）
if grep -qE '>[[:space:]]*"\$THERMAL_XML"' "$PFD"; then no "档③ 发现直接重定向写原表（不可逆，必须只用 bind）"
else ok "档③ 未直接改写原表（仅 bind）"; fi
# 5) bind 源在 WORK_DIR（卸载清目录前必须先 umount，否则源文件被删）
grep -qF '_tn="$WORK_DIR/thermal_neutral.xml"' "$PFD" && ok "档③ 中和表副本落在 WORK_DIR" || no "档③ 副本路径漂移（卸载清理顺序会失效）"
grep -qF 'chcon u:object_r:vendor_configs_file:s0' "$PFD" && ok "档③ SELinux 上下文对齐在位" || no "档③ chcon 丢失（Battery 读不到会退回出厂表）"
# 6) 卸载侧：umount 还原 + 删副本
grep -qF 'umount "$_TZC_XML"' $SRC/uninstall.sh && ok "uninstall 档③ umount 还原在位" || no "uninstall 档③ umount 丢失（卸载后中和表仍生效）"
grep -qF 'rm -f "$WORK_DIR/thermal_neutral.xml"' $SRC/uninstall.sh && ok "uninstall 档③ 副本清理在位" || no "uninstall 档③ 副本未清理"
# 7) WebUI 判据与脚本同源（路径必须一致，否则"自查显示已生效"而实际没挂）
grep -qF 'sys_thermal_control_config.xml' $FEAT && ok "WebUI 自查指向同一档位表路径" || no "WebUI 未指向档位表（自查与实现分裂）"
# 7b) 生效判据必须【内容比对】：/proc/mounts 在 KSU 下实测会看不到 bind（magic mount），
#     用 mount|grep 当判据会误报"未生效"。判据 = odm 文件与中和副本 md5 相同。
grep -qF 'md5sum "$f"' $FEAT && ok "WebUI 自查用内容比对（md5 相同=已生效）" || no "WebUI 自查仍非内容比对（mount 条数不可靠，会假红）"
grep -qF '/proc/self/mountinfo' $FEAT && ok "WebUI 自查含 mountinfo 对照（不把 0 条当未生效）" || no "WebUI 自查缺 mountinfo 对照说明"
# 7c) 空串陷阱：md5 取不到时不得判成 neutralized（0 vs 0 假通过）
grep -qF '[ -n "$a" ] && [ "$a" = "$b" ]' $FEAT && ok "WebUI md5 判据排除空串假相等" || no "WebUI md5 判据可被空串假通过"
grep -qF 'mount | grep -q sys_thermal_control_config' $FEAT && no "WebUI 自查退回 mount 条数判据（KSU 实测会假红）" || ok "WebUI 自查已不再用 mount 条数判据"
# 8) 读取时序自愈：pfs 记挂载时刻 → boot-completed 仅当 Battery 启动早于挂载才 kill 重读。
#    缺这段的风险：post-fs-data 执行时刻（本机 +8s）晚于 Battery 首读时，中和表白挂且无报错。
grep -qF 'thermal_bind_at' "$PFD" && ok "档③ 挂载时刻记账在位（thermal_bind_at）" || no "档③ 未记挂载时刻（时序自愈无从判定）"
grep -qF 'thermal_bind_at' $SRC/boot-completed.sh && ok "boot-completed 时序自愈读者在位" || no "boot-completed 缺时序自愈（Battery 早读时中和表白挂）"
grep -qF 'kill -9 "$_bp"' $SRC/boot-completed.sh && grep -qF '[ "$_bs" -lt "$_tba" ]' $SRC/boot-completed.sh && ok "时序自愈为条件触发（非每次开机盲杀）" || no "时序自愈条件判断丢失（可能退化为盲杀 Battery）"
grep -qF 'thermal_bind_at' $SRC/uninstall.sh && ok "uninstall 清理 thermal_bind_at" || no "uninstall 未清理 thermal_bind_at"

echo "═══ F21. 包归属基线（v2.3.19-fix：不复活用户卸载/禁用的包）═══"
# 事故：模块恢复路径无法区分"自己禁的"与"用户自己禁/卸的"，每次开机把用户卸载的包复活。
# 1) 基线机制三件套在位（service.sh）
for k in 'ORIG_STATE_FILE="$WORK_DIR/pkg_orig_state.txt"' 'pkg_live_state()' 'orig_state_of()' 'record_orig()' 'bootstrap_orig_states()'; do
  grep -qF "$k" $SRC/service.sh && ok "基线机制在位: $k" || no "基线机制缺失: $k"
done
# 2) 禁用侧必须先登记基线、并跳过非 enabled（用户既存）状态
sed -n '/^disable_pkg() {/,/^}/p' $SRC/service.sh | grep -q 'record_orig "$pkg"' && ok "disable_pkg 先登记基线" || no "disable_pkg 未登记基线"
sed -n '/^disable_pkg() {/,/^}/p' $SRC/service.sh | grep -q '非本模块改动' && ok "disable_pkg 跳过用户既存状态" || no "disable_pkg 未跳过用户既存状态"
# 3) 恢复侧必须基线门控 + 绝不 install-existing + 不复活 missing
sed -n '/^enable_pkg() {/,/^}/p' $SRC/service.sh | grep -q 'orig_state_of "$pkg"' && ok "enable_pkg 基线门控" || no "enable_pkg 无基线门控"
sed -n '/^enable_pkg() {/,/^}/p' $SRC/service.sh | grep -q '不复活' && ok "enable_pkg 不复活被用户卸载的包" || no "enable_pkg 无「不复活」分支"
# 6) 三态探测必须整行精确（-x）：防包名前缀撞车（com.oplus.ovoicemanager vs .wakeup 实测同装）
grep -q 'grep -qxF "package:$1"' $SRC/service.sh && ok "pkg_live_state 整行精确匹配（防前缀撞车）" || no "三态探测未用 -qxF（前缀撞车会误判存在）"
grep -q 'grep -qxF "package:$BOOTFIX_PKG"' $SRC/service.sh && ok "bootfix 包存在判断整行精确匹配（带 package: 前缀）" || no "bootfix 存在判断缺 package: 前缀（pm list 输出为 package:<name>，会永不命中）"
grep -q 'grep -qxF "package:$pkg"' $SRC/uninstall.sh && ok "uninstall 恢复循环整行精确匹配" || no "uninstall 恢复循环未用 -qxF"
echo "$ON" | grep -q 'grep -qxF "package:' && ok "WebUI 恢复探测整行精确匹配" || no "WebUI 探测未用 -qxF"
! grep -qE '^[^#]*install-existing' $SRC/service.sh && ok "service.sh 零 install-existing 执行（仅注释提及）" || no "service.sh 仍有 install-existing 执行行"
! grep -qE '^[^#]*install-existing' $SRC/uninstall.sh && ok "uninstall.sh 零 install-existing 执行" || no "uninstall.sh 仍有 install-existing 执行行"
# 4) 自举调用点存在且早于 PKG_TABLE 主循环；自举为幂等合并（不覆盖已有基线）
grep -q '^bootstrap_orig_states$' $SRC/service.sh && ok "bootstrap_orig_states 调用点在位" || no "自举未调用（旧版升级会丢基线认领）"
BL=$(sed -n '/^bootstrap_orig_states() {/,/^}/p' $SRC/service.sh)
echo "$BL" | grep -q 'orig_state_of "$_pkg"' && ok "自举幂等合并（跳过已有记录）" || no "自举会覆盖已有基线（危险：把用户操作当基线）"
echo "$BL" | grep -q 'com.wifi.masterkey.lite' && ok "自举覆盖 bootfix 包（masterkey）" || no "自举漏 bootfix 包"
echo "$BL" | grep -qF 'if [ "$_k" = "_bootfix" ] && ! is_off "bootfix_masterkey"; then _on=1; fi' && ok "_bootfix 仅在开关开启时按模块负责认领（关闭则不碰用户原状）" || no "_bootfix 认领未跟随 bootfix_masterkey 开关"
# 5) uninstall 侧按基线回滚 + 清理基线文件
grep -q 'ORIG_STATE_FILE="$WORK_DIR/pkg_orig_state.txt"' $SRC/uninstall.sh && ok "uninstall 读取同一基线表" || no "uninstall 未接基线表"
grep -q 'rm -f "$ORIG_STATE_FILE"' $SRC/uninstall.sh && ok "uninstall 清理基线文件（零残留）" || no "uninstall 未清理基线文件"

echo "═══ I. 云控域名 hosts 覆盖（v2.3.20 模块自带，不依赖 bindhosts）═══"
[ -f "$SRC/cloud_hosts.sh" ] && ok "cloud_hosts.sh 存在（模块自带 hosts 能力）" || no "缺 cloud_hosts.sh（社区用户无 bindhosts 时功能失效）"
grep -q "CLOUD_HOSTS_TAG_BEGIN=" $SRC/cloud_hosts.sh && ok "标记段常量存在（可幂等剥离/可还原）" || no "缺标记段常量"
for f in post-fs-data.sh service.sh boot-completed.sh; do
  grep -q 'cloud_hosts.sh' $SRC/$f && ok "$f 已接入 cloud_hosts.sh" || no "$f 未接入"
done
grep -q 'cloud_hosts_remove' $SRC/uninstall.sh && ok "uninstall.sh 卸载挂载层（可逆性）" || no "uninstall 未卸载 hosts 挂载层"
# 只允许 bind 挂载：不得出现直接改写 /system/etc/hosts 的写法
# （正则要求重定向符/命令后紧跟目标路径，避免把标记段里的 ">>>" 误判为写入）
BADW=$(grep -nE '(>>?[[:space:]]*"?/system/etc/hosts|cp[^|;&]*[[:space:]]+/system/etc/hosts|mv[^|;&]*[[:space:]]+/system/etc/hosts|sed -i[^|;&]*/system/etc/hosts)' $SRC/*.sh 2>/dev/null | grep -vE '^[^:]*:[0-9]+:[[:space:]]*#')
[ -z "$BADW" ] && ok "只 bind 不改写系统 hosts 文件" || { no "存在直接改写 /system/etc/hosts 的写法（必须只 bind）"; echo "$BADW" | sed 's/^/       /'; }
grep -q 'localhost' $SRC/cloud_hosts.sh && ok "合并结果带 localhost 安全闸（防空 hosts 断解析）" || no "缺 localhost 安全闸"
# 【防回归 2026-10-31】hosts.cloud 被 bind 后 mv 返回 EBUSY，旧写法 `mv ... 2>/dev/null` 吞错
# → 剥离从未生效 → 每次 apply 追加 7 行（实测累积 13 段）。必须保留原地覆盖兜底。
grep -q 'if ! cat "$_ch_tmp" > "$_ch_file"' $SRC/cloud_hosts.sh && ok "落盘用原地覆盖并显式判错（保持 inode，不产生 //deleted 挂载根）" || no "缺原地覆盖落盘（mv 换 inode 会让挂载根变成 //deleted）"
# 【防回归 2026-11-01 四次】mv 是「建新 inode + 改名」：被 bind 引用的旧 inode 变成 deleted，
# mountinfo 里 root 变 "...//deleted"，之后每次 bind 都因传播目标不存在报 ENOENT
# （实测：mount 源和目标都在，却报 No such file or directory，且末尾只查标记段 → 假绿）。
BADMV2=$(grep -nE '^[^#]*mv[^;|]*"\$_ch_tmp"' $SRC/cloud_hosts.sh 2>/dev/null)
[ -z "$BADMV2" ] && ok "落盘不含 mv（避免 //deleted 挂载根导致后续挂载 ENOENT）" || { no "仍有 mv 落盘写法"; echo "$BADMV2" | sed 's/^/       /'; }
# 【防回归 2026-11-01 五次】必须「先读生效 hosts，再 unshadow」：
#   umount 在 shared peer group 里会传播，先卸影子层会连带移除 /system/etc/hosts 上的
#   bindhosts 层（实测：先卸后读只读到本模块 341 字节旧文件，241727 行广告基线全丢）。
LN_SED=$(grep -n "sed '/^# >>> .*云控域名" $SRC/cloud_hosts.sh | head -1 | cut -d: -f1)
LN_UNS=$(grep -n '^    cloud_hosts_unshadow$' $SRC/cloud_hosts.sh | head -1 | cut -d: -f1)
if [ -n "$LN_SED" ] && [ -n "$LN_UNS" ] && [ "$LN_SED" -lt "$LN_UNS" ]; then
  ok "先读生效 hosts 再卸影子层（保住用户既有广告拦截基线）"
else
  no "读取与 unshadow 顺序颠倒（先卸会丢掉对方模块的基线）"
fi
grep -q 'cmp -s "$_ch_tmp" /system/etc/hosts' $SRC/cloud_hosts.sh && ok "幂等短路（内容已最新不重复挂载）" || no "缺幂等短路（挂载层会每开机叠加）"
BADMV=$(grep -nE '^[^#]*mv -f "\$CLOUD_HOSTS_FILE\.chk"' $SRC/cloud_hosts.sh 2>/dev/null)
[ -z "$BADMV" ] && ok "无旧的 .chk 直接 mv 写法（临时文件统一走 _ch_tmp）" || { no "仍有旧 .chk mv 写法"; echo "$BADMV" | sed 's/^/       /'; }
# 【防回归 2026-11-01】bindhosts 会把它的 hosts bind 到本模块 hosts.cloud 路径上
# （mountinfo 实锤），写 hosts.cloud 等于写对方文件；对方每天 10:00 的 cron 重新生成
# → 本模块标记段被抹掉 → 域名拦截静默失效（实测 10:00:03 被重写，标记段 1→0）。
# 必须保留：挂载表检测 + 私有副本兜底 + 写后回读校验。
grep -q '^cloud_hosts_shadowed()' $SRC/cloud_hosts.sh && ok "有挂载表覆盖检测（cloud_hosts_shadowed）" || no "缺覆盖检测（会把内容写进别的模块的文件）"
grep -q 'CLOUD_HOSTS_OWN_FILE=' $SRC/cloud_hosts.sh && ok "有私有副本路径常量（被覆盖时的兜底目标）" || no "缺私有副本常量"
grep -q '_ch_file="$CLOUD_HOSTS_OWN_FILE"' $SRC/cloud_hosts.sh && ok "被覆盖时自动切私有副本" || no "被覆盖时未切换（会继续污染对方文件）"
grep -q '写入后回读不到标记段' $SRC/cloud_hosts.sh && ok "写后回读校验（落盘失败必报错）" || no "缺写后回读校验"
grep -q 'mount -o bind "$_ch_file" /system/etc/hosts' $SRC/cloud_hosts.sh && ok "bind 源用选定的落盘文件" || no "bind 源未用 _ch_file（兜底副本形同虚设）"
BADMNT=$(grep -nE '^[^#]*mount .*bind "\$CLOUD_HOSTS_FILE"' $SRC/cloud_hosts.sh 2>/dev/null)
[ -z "$BADMNT" ] && ok "无「直接 bind hosts.cloud」旧写法（绕过覆盖检测）" || { no "仍有直接 bind hosts.cloud 的写法"; echo "$BADMNT" | sed 's/^/       /'; }
grep -q 'cloud_hosts_shadowed "$CLOUD_HOSTS_FILE" || rm -f' $SRC/cloud_hosts.sh && ok "清理时不删被覆盖的路径（不碰对方文件）" || no "清理逻辑未避开被覆盖路径"
# 【防回归 2026-11-01 二次】幂等短路必须同时校验「生效层就是我们的文件」（比 inode），
# 否则「内容恰好相同但生效层是别人的文件」会被误判为已生效，私有副本永不创建。
grep -q '_ch_top=$(stat -c%i /system/etc/hosts' $SRC/cloud_hosts.sh && ok "幂等短路校验生效层 inode（防「内容相同但层是别人的」误判）" || no "幂等短路未校验生效层归属（会被别人的文件蒙混过去）"
grep -qF '[ "$_ch_top" = "$_ch_own" ]' $SRC/cloud_hosts.sh && ok "短路条件含 inode 相等判定" || no "短路条件缺 inode 相等判定"
# 【防回归 2026-11-01 三次】/data/adb 下文件默认标签 adb_data_file，普通 app 读不到
# → 内容正确但整个 hosts 被忽略（域名照常解析到真实 IP）。必须 chcon 成 system_file。
grep -q 'chcon u:object_r:system_file:s0' $SRC/cloud_hosts.sh && ok "落盘后 chcon system_file（否则 app 读不到 hosts，拦截静默失效）" || no "缺 chcon（/data/adb 文件标签会让 hosts 被忽略）"
grep -q 'SELinux 标签是' $SRC/cloud_hosts.sh && ok "有标签校验（不是 system_file 就拒绝挂载）" || no "缺标签校验"
grep -q '^cloud_hosts_unshadow()' $SRC/cloud_hosts.sh && ok "有影子层清理（断开挂载传播，避免写进对方文件）" || no "缺影子层清理"
grep -q '^cloud_hosts_drop_stale()' $SRC/cloud_hosts.sh && ok "有失效挂载层清理（root=//deleted，否则后续 bind 报 ENOENT）" || no "缺失效挂载层清理"
grep -q 'bind 未生效（生效层 inode=' $SRC/cloud_hosts.sh && ok "最终生效判定比 inode（防「旧内容带标记段」假绿）" || no "最终判定仍只看标记段（挂载失败会假绿）"

echo "═══ J. 开发者选项语义（v2.3.19-fix：旧版参数写反，重启即失效）═══"
# 1) 禁止再出现"把开发者选项关掉"的写法（旧 bug 本体）
BADDEV=$(grep -nE 'settings[[:space:]]+put[[:space:]]+global[[:space:]]+development_settings_enabled[[:space:]]+0' $SRC/service.sh $SRC/boot-completed.sh $SRC/post-fs-data.sh 2>/dev/null | grep -vE ':[0-9]+:[[:space:]]*#')
[ -z "$BADDEV" ] && ok "无 development_settings_enabled 0 写入（重启失效的根因已消除）" || { no "仍有把开发者选项关掉的写入"; echo "$BADDEV" | sed 's/^/       /'; }
# 2) 禁止再写 lock=1（该属性在 ColorOS 无读取方，写了只会误导）
BADLOCK=$(grep -nE 'setprop[[:space:]]+persist\.dev\.option\.lock[[:space:]]+1' $SRC/*.sh 2>/dev/null | grep -vE ':[0-9]+:[[:space:]]*#')
[ -z "$BADLOCK" ] && ok "无 persist.dev.option.lock 1 写入" || { no "仍在写 lock=1"; echo "$BADLOCK" | sed 's/^/       /'; }
# 3) 开启分支必须写 1
sed -n '/3\. 开发者选项保持开启/,/^fi$/p' $SRC/service.sh | grep -qE 'development_settings_enabled[[:space:]]+1' \
  && ok "service.sh 开启分支写 enabled=1（保持开启语义）" || no "service.sh 未写 enabled=1"
# 4) 关闭分支不得改用户选择
sed -n '/3\. 开发者选项保持开启/,/^fi$/p' $SRC/service.sh | sed -n '/^else$/,$p' | grep -qE 'settings[[:space:]]+put[[:space:]]+global[[:space:]]+development_settings_enabled' \
  && no "service.sh 关闭分支仍写 development_settings_enabled（应只清 lock）" || ok "service.sh 关闭分支不碰用户选择（只清 lock）"
# 5) boot-completed 兜底存在
grep -q 'DevLock' $SRC/boot-completed.sh && grep -q 'development_settings_enabled 1' $SRC/boot-completed.sh \
  && ok "boot-completed.sh 有开机兜底（拉回 enabled=1）" || no "boot-completed.sh 缺开机兜底"
# 6) WebUI 自检方向必须与语义同向：=1 判 on
grep -q "development_settings_enabled 2>/dev/null)\" = \"1\" && echo on" $FEAT \
  && ok "WebUI checkCmd 以 =1 判 on（与语义同向）" || no "WebUI checkCmd 方向仍是反的"
grep -q "= \"0\" && echo locked" $FEAT && no "WebUI checkCmd 仍以 =0 判 locked（旧 bug 残留）" || ok "WebUI 无 =0 判 locked 残留"
# 7) 卸载侧不替用户改回来
grep -nE 'development_settings_enabled' $SRC/uninstall.sh 2>/dev/null | grep -vE '^[0-9]+:[[:space:]]*#' \
  && no "uninstall.sh 仍在写 development_settings_enabled（应只清 lock）" || ok "uninstall.sh 不写 development_settings_enabled"

echo "═══ K. 开关语义：关 = 出厂值，开 = 改默认（v2.3.20 / v2.3.21 全量审计）═══"
# 背景：开发者选项那类 bug 的通用形态有三种——
#   ① 真反向（关分支把出厂开着的东西关掉）
#   ② 关分支写"看起来像默认"的猜测值（比出厂更激进/更保守）
#   ③ 写根本没有读取方的属性（空转，开关看着有效其实什么都没做）
# 本节把三类都钉死，防止回潮。
# 1) 已实测"无此 sysctl / 整数文件写字符串必失败"的参数，脚本里不得再出现
BADP=$(grep -nE 'debug_mask|dirty_background_ratio|printk_console_loglevel|khugepaged/defrag' $SRC/service.sh $SRC/uninstall.sh 2>/dev/null | grep -vE '^[^:]*:[0-9]+:[[:space:]]*#')
[ -z "$BADP" ] && ok "无 debug_mask / dirty_background_ratio / printk_console_loglevel / khugepaged 写入" || { no "仍有已证伪的内核参数写入"; echo "$BADP" | sed 's/^/       /'; }
# 1b) 【v2.3.21】service.sh 不得再写这 5 项：
#     swappiness（方向反：zram 应 ≥100）/ printk（console=ttynull，零收益）/
#     compact_unevictable_allowed（禁止压缩 mlocked 页，反作用）/
#     dirty_ratio（bg=5% 抢先，实测空转）/ THP-defrag（enabled=never 时无意义）。
#     uninstall.sh 仍保留它们作"旧版升级残留"回滚，故本断言只查 service.sh。
GONE=$(grep -nE 'swappiness|compact_unevictable_allowed|dirty_ratio|kernel/printk|transparent_hugepage' $SRC/service.sh 2>/dev/null | grep -vE '^[0-9]+:[[:space:]]*#')
[ -z "$GONE" ] && ok "service.sh 已停写 swappiness / compact_unevictable_allowed / dirty_ratio / printk / THP（v2.3.21~22）" || { no "service.sh 仍在写已删除的内核参数"; echo "$GONE" | sed 's/^/       /'; }
# 2) 【v2.3.22】extra_kernel_optimization 整个开关已删除（实测空转），三处必须同步无残留
#    （注释里会提到这些名字，故判定前先剥注释行）
grep -m1 'ALL_KEYS="' $COMMON | grep -q extra_kernel_optimization \
  && no "ALL_KEYS 仍含 extra_kernel_optimization" || ok "ALL_KEYS 已无 extra_kernel_optimization"
grep -q "key: 'extra_kernel_optimization'" $FEAT \
  && no "WebUI 仍有 extra_kernel_optimization 开关" || ok "WebUI 已无 extra_kernel_optimization 开关"
grep -n 'extra_kernel_optimization' $SRC/service.sh 2>/dev/null | grep -vE '^[0-9]+:[[:space:]]*#' | grep -q . \
  && no "service.sh 代码行仍引用 extra_kernel_optimization" || ok "service.sh 仅在注释中提及该开关（无代码引用）"
# 3) memory_io 关闭分支必须与实测出厂一致（v2.3.21 后只剩 2 项）
MSEG=$(sed -n '/7\. 内存\/IO 优化/,/^fi$/p' $SRC/service.sh)
MCODE=$(printf '%s\n' "$MSEG" | grep -vE '^[[:space:]]*#')
echo "$MCODE" | sed -n '/^else$/,$p' | grep -qE 'echo 1 > /proc/sys/kernel/sched_schedstats' && ok "memory_io 关闭 sched_schedstats=1（atrace.rc:10 出厂）" || no "memory_io 关闭 sched_schedstats 不符"
echo "$MCODE" | sed -n '/^else$/,$p' | grep -qE 'echo 100 > /proc/sys/vm/vfs_cache_pressure' && ok "memory_io 关闭 vfs_cache_pressure=100（vmscan.c:74 默认）" || no "memory_io 关闭 vfs_cache_pressure 不符"
# 4) 零读取方属性：service.sh 与 uninstall.sh 都不得再 setprop
DEADPROPS='persist\.sys\.monitor|persist\.sys\.hotstart|persist\.debug\.kept|persist\.sys\.profiler_ms|persist\.sys\.strictmode|persist\.traced\.enable|persist\.traced_perf\.enable|persist\.sys\.assert\.panic'
BADD=$(grep -nE "setprop[[:space:]]+($DEADPROPS)" $SRC/service.sh $SRC/uninstall.sh $SRC/post-fs-data.sh $SRC/boot-completed.sh 2>/dev/null | grep -vE '^[^:]*:[0-9]+:[[:space:]]*#')
[ -z "$BADD" ] && ok "零读取方属性已全部停写（service/uninstall/post-fs-data/boot-completed）" || { no "仍有零读取方属性的 setprop（空转开关）"; echo "$BADD" | sed 's/^/       /'; }
# 5) 一个属性只有一个主人：kill 段不得再写 preload
sed -n '/5\. 进程查杀/,/^fi$/p' $SRC/service.sh | grep -n 'persist.sys.preload' | grep -vE '^[0-9]+:[[:space:]]*#' | grep -q 'persist.sys.preload' && no "kill_redundant 段仍写 preload（与「预加载」开关抢主）" || ok "preload 单主人：kill 段不再写"
# 6) 唯一有效属性必须仍被写
sed -n '/6\. 预加载/,/^fi$/p' $SRC/service.sh | grep -q 'setprop persist.sys.preload 0' && ok "预加载开关仍写 preload=0（唯一有读取方 /system_ext/bin/iopgp）" || no "预加载开关实现缺失"
# 7) uninstall 内核回滚与 service 同源
#    【v2.3.21 纠正】printk 出厂值不是 "4 6 1 7"（那是 init.qti.kernel.rc:44 的早期值，
#    随后被 /vendor/bin/init.qcom.sh:455-465 按 build.type 覆盖：user→"4 3 1 4"、
#    userdebug/eng→"6 6 1 7"）。uninstall 必须镜像同一判定，不能写死。
grep -qE 'echo "6 6 1 7" > /proc/sys/kernel/printk' $SRC/uninstall.sh \
  && grep -qE 'echo "4 3 1 4" > /proc/sys/kernel/printk' $SRC/uninstall.sh \
  && ok "uninstall printk 回滚镜像 init.qcom.sh（user→4 3 1 4 / userdebug,eng→6 6 1 7）" || no "uninstall printk 回滚未镜像 build.type"
WRONGP=$(grep -nE 'echo "4 6 1 7"' $SRC/service.sh $SRC/uninstall.sh 2>/dev/null | grep -vE '^[^:]*:[0-9]+:[[:space:]]*#')
[ -z "$WRONGP" ] && ok "无脚本把早期值 \"4 6 1 7\" 当终值写回" || { no "仍有脚本写死 \"4 6 1 7\"（非系统终值）"; echo "$WRONGP" | sed 's/^/       /'; }
grep -qE 'echo never > /sys/kernel/mm/transparent_hugepage/enabled' $SRC/uninstall.sh \
  && grep -qE 'echo never > /sys/kernel/mm/transparent_hugepage/defrag' $SRC/uninstall.sh \
  && ok "uninstall THP 回滚写厂商终值 never（enabled + defrag；不是内核默认 madvise）" || no "uninstall THP 回滚不是出厂终值 never"
#    ⚠️ 回归项：uninstall 写 madvise 会让 ON 用户卸载后不重启的窗口里 THP 被打开
WRONGT=$(grep -nE 'echo madvise > /sys/kernel/mm/transparent_hugepage' $SRC/uninstall.sh 2>/dev/null | grep -vE '^[^:]*:[0-9]+:[[:space:]]*#')
[ -z "$WRONGT" ] && ok "uninstall 不再写 THP=madvise（避免卸载后把 THP 打开）" || { no "uninstall 仍写 THP=madvise（会把 ON 用户的 THP 翻成开启）"; echo "$WRONGT" | sed 's/^/       /'; }
# 7b) 【v2.3.21】service.sh 已停写 3 项，uninstall 必须保留它们的"旧版残留"回滚
#     （升级用户不重启就卸载时，本机还留着旧版写入的值）
LEGACY_OK=1
for _p in 'echo 100 > /proc/sys/vm/swappiness' \
          'echo 1 > /proc/sys/vm/compact_unevictable_allowed' \
          'echo 20 > /proc/sys/vm/dirty_ratio'; do
  grep -qF "$_p" $SRC/uninstall.sh || { LEGACY_OK=0; echo "       缺: $_p"; }
done
[ "$LEGACY_OK" = "1" ] && ok "uninstall 保留 3 项旧版残留回滚（swappiness/compact/dirty_ratio；THP 两项见上条）" || no "uninstall 旧版残留回滚缺失（升级用户卸载后会留旧值）"
# 8) WebUI 云控开关自检必须查自身域名（整段标记会让"只开 scene"误报）
grep -q 'htms.heytapmobi.com\$' $FEAT && ok "block_cloud_hosts checkCmd 用自身域名判定" || no "block_cloud_hosts checkCmd 未用自身域名"
grep -qF '"htms.heytapmobile.com"' $SRC/cloud_hosts.sh && ok "云控备用域名 htms.heytapmobile.com 已覆盖" || no "云控备用域名 htms.heytapmobile.com 缺失（主域被拦后 SDK 会回退）"
grep -q 'errlog.umeng.com\$' $FEAT && ok "block_sdk_telemetry checkCmd 用自身域名判定" || no "block_sdk_telemetry checkCmd 未用自身域名"
# 8b) 第三方 SDK 遥测开关三处齐全（域名定义 / 开机复核 / WebUI 卡片）
grep -q 'is_on "block_sdk_telemetry"' $SRC/cloud_hosts.sh && ok "cloud_hosts.sh 有 block_sdk_telemetry 域名块" || no "cloud_hosts.sh 缺 block_sdk_telemetry"
grep -q 'is_on "block_sdk_telemetry"' $SRC/boot-completed.sh && ok "boot-completed.sh 复核判断含 block_sdk_telemetry" || no "boot-completed.sh 复核判断缺 block_sdk_telemetry"
grep -q "key: 'block_sdk_telemetry'" $FEAT && ok "WebUI 有 block_sdk_telemetry 卡片" || no "WebUI 缺 block_sdk_telemetry 卡片"
# 8c) 55 个遥测域名必须全在 cloud_hosts.sh 里（防漏写/写错）
SDK_MISS=""
for d in errlog.umeng.com errlogos.umeng.com errnewlog.umeng.com errnewlogos.umeng.com offmsg.umeng.com aspect-upush.umeng.com msg.umengcloud.com alogus.umeng.com alogsus.umeng.com apmlog.snssdk.com rtapplog.snssdk.com rtlog.snssdk.com cgp.snssdk.com h.trace.qq.com otheve.beacon.qq.com astat.bugly.qcloud.com astat.bugly.cros.wr.pvp.net cgi.qplus.com rttgpsreport.map.qq.com mdap.alipaylog.com cn-hangzhou-mas-log.cloud.alipay.com adx.ads.oppomobile.com ad.oceanengine.com athena-api.oceanengine.com api-audit.heytapmobi.com ilogkit-service-cn.allawntech.com u.bot.heytapmobi.com bugtrace.3g.qq.com stat.huluxia.com kernellog.browser.heytapmobi.com dev-xlog-service.wanyol.com logu.hpplay.cn collect.ux.21cn.com mdap.alipay.com mdap.mpaas.cn-hangzhou.aliyuncs.com loggw-extiny.alipay.com rtlog.zijieapi.com toblog-alink.ctobsnssdk.com tobapplog.volceapplog.com toblog.volceapplog.com cnlogs.umeng.com ulogs.umeng.com ulogs.umengcloud.com plbslog.umeng.com pslog.umeng.com preulogs.umeng.com apiinit.amap.com log.qchannel03.cn epoch-cn.cdo.heytapmobi.com epoch.cdo.oppomobile.com nearby.dc.oppomobile.com cort-report-cn.heytapmobi.com ocloud-webdata-cn.heytapmobi.com mdp-usertrace-cn.wanyol.com usertrace-inter-cn.wanyol.com; do
  grep -qF "\"$d\"" $SRC/cloud_hosts.sh || SDK_MISS="$SDK_MISS $d"
done
[ -z "$SDK_MISS" ] && ok "55 个遥测域名全在 cloud_hosts.sh" || no "cloud_hosts.sh 缺域名:$SDK_MISS"
# 9) 第二批空转属性（block_ota / block_ads / disable_logd / 主题）必须停写
#    取证：logd 系列是临时 umount 后 grep 真实二进制（bind 覆盖会导致假阴性）；
#          其余为全机 APK dex（含 /my_*）+ lib64 + bin + init rc 全扫 0 命中。
DEAD2='persist\.ota\.auto_download|persist\.sys\.recovery_update|persist\.sys\.ota\.disabled|persist\.sys\.oplus\.(ad_enable|personalized_ad)|persist\.ad\.track|persist\.sys\.usage_stat_enable|persist\.oppo\.collect|persist\.sys\.lockscreen_magazine|logd\.logpersistd|persist\.logd\.disabled'
BADD2=$(grep -nE "setprop[[:space:]]+($DEAD2)" $SRC/*.sh 2>/dev/null | grep -vE '^[^:]*:[0-9]+:[[:space:]]*#')
[ -z "$BADD2" ] && ok "第二批空转属性已停写（OTA/广告/logd/主题共 12 个）" || { no "仍有第二批空转属性的 setprop"; echo "$BADD2" | sed 's/^/       /'; }
# 10) 广告相关 5 个 Settings 键同样不得再写
BADS=$(grep -nE 'settings[[:space:]]+put[[:space:]]+(global|secure)[[:space:]]+(oppo_ad_enabled|oppo_ad_personalization|oppo_experience_plan|oppo_data_collection|device_experience_enabled)' $SRC/*.sh 2>/dev/null | grep -vE '^[^:]*:[0-9]+:[[:space:]]*#')
[ -z "$BADS" ] && ok "广告相关 5 个 Settings 键已停写（全机 0 读取方）" || { no "仍在写广告 Settings 键"; echo "$BADS" | sed 's/^/       /'; }
# 11) 真实机制不能被误删（删空转属性 ≠ 删功能）
sed -n '/2\. OTA 阻断/,/^fi$/p' $SRC/service.sh | grep -q 'disable_pkg "com.oplus.ota" "block_ota"' \
  && ok "block_ota 真实机制仍在（禁 5 包 + 停引擎）" || no "block_ota 功能被误删"
sed -n '/4\. 广告与数据收集屏蔽/,/^fi$/p' $SRC/service.sh | grep -q 'disable_pkg "com.oplus.statistics.rom" "block_ads_and_tracking"' \
  && ok "block_ads 真实机制仍在（禁 4 包）" || no "block_ads 功能被误删"
sed -n '/1\. Logd/,/^fi$/p' $SRC/service.sh | grep -q 'setprop ctl.stop logd' \
  && ok "disable_logd 真实机制仍在（ctl.stop，init 控制属性）" || no "disable_logd 机制被误删"
grep -q 'mount -o bind "$DUMMY" "$TARGET"' $SRC/post-fs-data.sh && ok "logd 覆盖仍走 bind（post-fs-data）" || no "logd bind 覆盖丢失"
# 12) 主题开关只由 PKG_TABLE 承担，不得再出现属性写入段
sed -n '/17\. 主题/,/二级分组总开关/p' $SRC/service.sh | grep -nE '^[[:space:]]*setprop' && no "主题段仍有 setprop" || ok "主题开关纯包驱动（无属性写入）"

echo "═══ F22. 临时 root（late-load）持久化门控（2026-12-26）═══"
# 背景：late-load（免刷机临时 root）冷重启即回无 root，模块脚本不再运行 →
#   pm disable / persist 属性 / Settings.Global 等持久写入无法自动回滚。
#   规则：脚本跳过持久化写入段（日志写明「临时 root：跳过持久化项」），
#   保留 bind / sysctl / kill / hosts 等瞬态操作；WebUI 禁用分支只写 config 不即时 pm。
# 【v2.3.39】判定函数抽到 lib/common.sh 单一来源；三脚本必须 source 并调用 detect_late_load_root
grep -q 'is_late_load_root() {' "$COMMON" && grep -q 'KSU_LATE_LOAD' "$COMMON" && grep -q 'KSU_RUNTIME_MODE' "$COMMON" \
  && ok "lib/common.sh 含 late-load 判定（KSU_LATE_LOAD / KSU_RUNTIME_MODE + ksud 兜底）" \
  || no "lib/common.sh 缺 late-load 判定"
grep -qF "grep -qE 'late_load: true|runtime_mode: late-load'" "$COMMON" \
  && ok "lib/common.sh ksud 兜底同时认 late_load: true 与 runtime_mode: late-load（与 WebUI 同判据）" \
  || no "lib/common.sh ksud 兜底未认 runtime_mode: late-load"
for _f in service.sh post-fs-data.sh boot-completed.sh; do
  grep -q '\. "$MODDIR/lib/common.sh"' "$SRC/$_f" && grep -q '^detect_late_load_root$' "$SRC/$_f" \
    && ok "$_f source lib/common.sh 并调用 detect_late_load_root" \
    || no "$_f 未 source lib/common.sh 或未调用 detect_late_load_root"
done
DP_BODY=$(sed -n '/^disable_pkg() {/,/^}/p' $SRC/service.sh)
DP_G=$(echo "$DP_BODY" | grep -n 'LATE_LOAD_ROOT' | head -1 | cut -d: -f1)
DP_P=$(echo "$DP_BODY" | grep -n 'pm disable-user' | head -1 | cut -d: -f1)
if [ -n "$DP_G" ] && [ -n "$DP_P" ] && [ "$DP_G" -lt "$DP_P" ] && echo "$DP_BODY" | grep -q '临时 root：跳过持久化项（pm disable）'; then
  ok "disable_pkg 先 gate 再 pm disable（临时 root 跳过并记日志）"
else
  no "disable_pkg 缺临时 root gate 或顺序错误 (gate=$DP_G pm=$DP_P)"
fi
sed -n '/^enable_pkg() {/,/^}/p' $SRC/service.sh | grep -q 'LATE_LOAD_ROOT' \
  && no "enable_pkg 被错误 gate（恢复路径应保留）" || ok "enable_pkg 未被 gate（恢复路径照常）"
grep -A4 'BOOTFIX_PKG="com.wifi.masterkey.lite"' $SRC/service.sh | grep -q 'LATE_LOAD_ROOT' \
  && ok "bootfix 直接 pm disable 前有临时 root gate" || no "bootfix 缺临时 root gate"
sed -n '/3\. 开发者选项保持开启/,/^fi$/p' $SRC/service.sh | grep -q 'LATE_LOAD_ROOT' \
  && ok "service.sh DevLock 段有临时 root gate（settings/persist 跳过）" || no "service.sh DevLock 段无 gate"
sed -n '/6\. 预加载/,/^fi$/p' $SRC/service.sh | grep -q 'LATE_LOAD_ROOT' \
  && ok "service.sh Preload 段有临时 root gate（persist.sys.preload 跳过）" || no "service.sh Preload 段无 gate"
sed -n '/1\. Logd/,/^fi$/p' $SRC/service.sh | grep -q 'LATE_LOAD_ROOT' \
  && no "Logd 瞬态段被错误 gate（临时 root 下应保留）" || ok "Logd 瞬态段未被 gate（临时 root 下仍生效）"
sed -n '/去温控·档② oiface/,/^fi$/p' $SRC/post-fs-data.sh | grep -q 'LATE_LOAD_ROOT' \
  && ok "post-fs-data oiface 段有临时 root gate" || no "post-fs-data oiface 段无 gate"
grep -q 'LATE_LOAD_ROOT' $SRC/boot-completed.sh \
  && ok "boot-completed DevLock 兜底有临时 root gate" || no "boot-completed DevLock 无 gate"
# WebUI：late-load 探测 + 显著警告 + 禁用分支只写 config 不即时 pm
WUI=$SRC/webroot/index.html
grep -q 'lateLoadRoot: null' $WUI && grep -q 'ksud debug info' $WUI && grep -q 'late_load:' $WUI && grep -q 'runtime_mode:' $WUI \
  && ok "WebUI 有 late-load 三态判定（data + mounted 探 ksud debug info）" || no "WebUI 缺 late-load 判定"
grep -q 'class="late-load-banner" v-if="lateLoadRoot === true"' $WUI && grep -q '只能重新越狱进入临时 root 或 recovery 恢复' $WUI \
  && ok "WebUI 有临时 root 显著警告条（含冷重启不可回滚/recovery 提示）" || no "WebUI 缺临时 root 警告条"
WSW=$(sed -n '/onSwitchChange: function/,/^    },/p' $WUI)
echo "$WSW" | grep -q '_lateLoadPass' && echo "$WSW" | grep -q 'self.lateLoadRoot === true && wantOn' && echo "$WSW" | grep -q '未执行 pm disable' \
  && ok "onSwitchChange：临时 root 先确认、禁用分支不即时 pm" || no "onSwitchChange 临时 root 门控缺失"
WPK=$(sed -n '/onPkgSwitch: function/,/^    },/p' $WUI)
echo "$WPK" | grep -q '_lateLoadPkgPass' && echo "$WPK" | grep -q '未执行 pm disable' \
  && ok "onPkgSwitch：临时 root 禁用分支只存配置不即时 pm" || no "onPkgSwitch 临时 root 门控缺失"
grep -q 'self.lateLoadRoot === true && pp.disable' $WUI && grep -q 'lateSkip' $WUI \
  && ok "导入配置：临时 root 跳过 pm disable 分支（保留 pm enable）" || no "导入配置缺临时 root 禁用分支拦截"
WSG=$(sed -n '/onSubGroupSwitch: function/,/^    },/p' $WUI)
echo "$WSG" | grep -q '_lateLoadPass' && echo "$WSG" | grep -q '仅保存配置' \
  && ok "分组总开关（onSubGroupSwitch）同走确认门（取消不改 config）" || no "onSubGroupSwitch 缺确认门"

echo "═══ F23. 软重启重放保护（v2.3.38 · 2026-12-26 挂载风暴事故修复）═══"
# 事故：KSU 软重启在【运行中的系统】上重跑 post-fs-data.sh（stop → on_post_fs_data → start），
#   本脚本无条件重新 mount → busybox mount 卡在 attach_recursive_mnt 50~84s（RCU stall）→
#   system_server 被 watchdog 连续杀死；bootloop 计数被重放推到 4 → 模块自写 disable 停用。
# 修复：同 boot_id 跳过 + 并发锁 + bootloop 分支写完 disable 即 exit 0。
PFD=$SRC/post-fs-data.sh
grep -qF 'BOOT_ID_FILE="$WORK_DIR/.last_boot_id"' "$PFD" && ok "boot_id 记录路径在位" || no "boot_id 记录路径丢失"
grep -qF '/proc/sys/kernel/random/boot_id' "$PFD" && ok "判据读 kernel boot_id（软重启不改内核）" || no "未读 boot_id 判据"
L_BI=$(grep -n 'CUR_BOOT_ID=$(cat /proc/sys/kernel/random/boot_id' "$PFD" | head -1 | cut -d: -f1)
L_CNT=$(grep -n 'CURRENT_COUNT=$(cat "$BOOT_COUNT_FILE"' "$PFD" | head -1 | cut -d: -f1)
L_TR=$(grep -n '^: > "$LOG_FILE"' "$PFD" | head -1 | cut -d: -f1)
if [ -n "$L_BI" ] && [ -n "$L_CNT" ] && [ -n "$L_TR" ] && [ "$L_BI" -lt "$L_TR" ] && [ "$L_TR" -lt "$L_CNT" ]; then
  ok "门控顺序正确：boot_id 判定 → log 截断 → bootloop 计数（重放不增计数、不丢日志）"
else
  no "门控顺序错误 (boot_id=$L_BI truncate=$L_TR count=$L_CNT)"
fi
sed -n "$L_BI,+4p" "$PFD" | grep -q 'exit 0' && ok "boot_id 相同分支 exit 0（不挂载、不增计数）" || no "跳过分支缺 exit 0"
grep -qF 'LOCK_DIR="$WORK_DIR/.post-fs-data.lock"' "$PFD" && grep -q 'mkdir "\$LOCK_DIR"' "$PFD" \
  && ok "并发锁（原子 mkdir）在位" || no "缺并发锁（并发 mount 会叠加传播）"
grep -qF "trap 'rm -rf \"\$LOCK_DIR\" 2>/dev/null' 0" "$PFD" && ok "锁释放 trap 在位（信号 0，兼容 mksh）" || no "锁 trap 缺失（锁泄漏到下次开机）"
sed -n '/^LOCK_DIR=/,/^trap /p' "$PFD" | grep -qF '[ "$_lk_id" = "$CUR_BOOT_ID" ]' \
  && ok "并发锁区分同 boot 在跑（只有过期锁才清）" || no "并发锁未区分同 boot 在跑"
sed -n '/CURRENT_COUNT" -ge 3/,/^fi$/p' "$PFD" | grep -q 'exit 0' \
  && ok "bootloop 分支写 disable 后 exit 0（不再继续 remount）" || no "bootloop 分支缺 exit 0（事故里继续 remount）"
# 【v2.3.39】手动重新启用后不得被旧计数再次禁用（2026-12-26：计卡 4 + flag 在 → "模块无法开启"）
sed -n '/^BOOT_COUNT_FILE=/,/^CURRENT_COUNT=\$((CURRENT_COUNT + 1))/p' "$PFD" | grep -q 'if \[ -f "\$BOOTLOOP_FLAG" \]' \
  && sed -n '/^BOOT_COUNT_FILE=/,/^CURRENT_COUNT=\$((CURRENT_COUNT + 1))/p' "$PFD" | grep -q 'CURRENT_COUNT=0' \
  && ok "bootloop_flag 存在 = 用户已手动重新启用 → 计数清零重来（不再立即再禁用）" \
  || no "手动重新启用仍会被旧计数（≥3）立刻再禁用 —— 表现就是模块无法开启"
grep -qF 'rm -f "$WORK_DIR/.last_boot_id"' $SRC/uninstall.sh && ok "uninstall 清理 .last_boot_id" || no "uninstall 未清理 .last_boot_id"
grep -qF 'rm -rf "$WORK_DIR/.post-fs-data.lock"' $SRC/uninstall.sh && ok "uninstall 清理并发锁目录" || no "uninstall 未清理并发锁目录"
grep -qF '/proc/sys/kernel/random/boot_id' $SRC/customize.sh && grep -qF '.last_boot_id' $SRC/customize.sh \
  && ok "customize.sh 安装时即记 boot_id（装完不冷重启直接软重启也不重放）" || no "customize.sh 未记 boot_id（首装后软重启仍会重放挂载）"

echo "═══ F24. 离线沙箱 + spec 单一数据源（v2.3.39 固化）═══"
bash "$CI/sandbox_late_load.sh" >/dev/null 2>&1 && ok "late-load 离线沙箱全通过（31 项）" \
  || { no "late-load 离线沙箱失败"; bash "$CI/sandbox_late_load.sh" 2>&1 | grep FAIL | sed 's/^/       /'; }
node "$CI/check_spec.js" >/dev/null 2>&1 && ok "spec/features.json ↔ 各处清单一致" \
  || { no "spec 校验失败"; node "$CI/check_spec.js" 2>&1 | grep '❌' | sed 's/^/       /'; }
# 【v2.3.39 实机踩坑】audit11.js 仍从 index.html 取 FEATURES → eval('()') SyntaxError（拆分后漏改此文件）
grep -qF "webroot/assets/features.js" "$CI/audit11.js" && ok "audit11.js 从 features.js 取 FEATURES（拆分后不漏改）" \
  || no "audit11.js 仍读 index.html 的 FEATURES（拆分后必崩）"

echo "════════ 结果：$P 通过 / $F 失败 ════════"
[ "$F" = "0" ] && echo "🎉 全部通过" || echo "⚠️ 有失败项"
exit $F