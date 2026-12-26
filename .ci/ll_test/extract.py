#!/usr/bin/env python3
"""从真实仓库脚本里提取 late-load 门控代码块，供离线沙箱测试（不改源文件）。

用法：python3 .ci/ll_test/extract.py
输出：.ci/.tmp/ll_test_work/（gitignored；只读提取，不触碰设备/系统）
"""
import os
import pathlib
import re
import shutil

SRC = pathlib.Path(__file__).resolve().parents[2]      # 仓库根（本文件在 .ci/ll_test/ 下）
OUT = SRC / '.ci' / '.tmp' / 'll_test_work'
if OUT.exists():
    shutil.rmtree(OUT)
OUT.mkdir(parents=True)

def lines_of(name):
    return (SRC / name).read_text().splitlines()

def find_line(lines, needle, start=0):
    for i in range(start, len(lines)):
        if needle in lines[i]:
            return i
    raise SystemExit('anchor not found: %r' % needle)

def find_exact(lines, text, start=0):
    for i in range(start, len(lines)):
        if lines[i] == text:
            return i
    raise SystemExit('exact line not found: %r' % text)

def extract_if(lines, start_idx):
    """从 start_idx 起（必须以 if 开头）按 if/fi 嵌套提取完整块。"""
    depth = 0
    started = False
    out = []
    for i in range(start_idx, len(lines)):
        stripped = lines[i].strip()
        if re.match(r'^if\b', stripped):
            depth += 1
            started = True
        if re.match(r'^fi(\s|;|$)', stripped):
            depth -= 1
        out.append(lines[i])
        if started and depth == 0:
            return '\n'.join(out), i
    raise SystemExit('unclosed if at line %d: %s' % (start_idx, lines[start_idx]))

def write(name, text):
    p = OUT / name
    p.write_text(text + '\n')
    return p

# ---- disable_pkg 函数 ----
svc = lines_of('service.sh')
s = find_line(svc, 'disable_pkg() {')
e = find_exact(svc, '}', s)
write('disable_pkg.sh', '\n'.join(svc[s:e + 1]))

# ---- bootfix 块（if [ "$PMS_READY" = "1" ]; then ... fi） ----
bf = find_line(svc, 'BOOTFIX_PKG="com.wifi.masterkey.lite"')
bi = bf - 1
assert svc[bi].strip() == 'if [ "$PMS_READY" = "1" ]; then', svc[bi]
blk, _ = extract_if(svc, bi)
write('block_bootfix.sh', blk)

# ---- service.sh DevLock 段 ----
c = find_line(svc, '# 【警告】写的是 Settings.Global')
i = find_line(svc, 'if [ "$LATE_LOAD_ROOT" = "1" ]; then', c)
blk, _ = extract_if(svc, i)
write('block_devlock_service.sh', blk)

# ---- service.sh Preload 段 ----
c = find_line(svc, '唯一有效：persist.sys.preload')
i = find_line(svc, 'if [ "$LATE_LOAD_ROOT" = "1" ]; then', c)
blk, _ = extract_if(svc, i)
write('block_preload_service.sh', blk)

# ---- post-fs-data oiface 段 ----
pfd = lines_of('post-fs-data.sh')
c = find_line(pfd, 'OIFACE_ORIG="$WORK_DIR/oiface_orig.txt"')
i = find_line(pfd, 'if [ "$LATE_LOAD_ROOT" = "1" ]; then', c)
blk, _ = extract_if(pfd, i)
write('block_oiface_postfs.sh', blk)

# ---- boot-completed DevLock 段 ----
bc = lines_of('boot-completed.sh')
c = find_line(bc, '# 【警告】写 Settings.Global 数据库')
i = find_line(bc, 'if [ "$LATE_LOAD_ROOT" = "1" ]; then', c)
blk, _ = extract_if(bc, i)
write('block_devlock_bootcompleted.sh', blk)

# ---- is_late_load_root / detect_late_load_root（v2.3.39 起统一在 lib/common.sh 单一来源） ----
# 三脚本只调用 detect_late_load_root；沙箱从公共库提取函数体并替换 ksud 路径为桩
common = lines_of('lib/common.sh')
s = find_line(common, 'is_late_load_root() {')
e = find_exact(common, '}', s)
d = find_line(common, 'detect_late_load_root() {')
de = find_exact(common, '}', d)
body = '\n'.join(common[s:e + 1] + [''] + common[d:de + 1])
body = body.replace('/data/adb/ksu/bin/ksud', str(OUT / 'ksud_stub'))
write('detect_common.sh', body)

# 没有 ksud 可用的版本（验证 fallback 不会误判）
d_noksud = body.replace(str(OUT / 'ksud_stub'), '/nonexistent/ksud')
write('detect_noksud.sh', d_noksud.strip())

# ksud stub
stub = OUT / 'ksud_stub'
stub.write_text('''#!/bin/sh
case "${KSU_STUB_MODE:-false}" in
  true)  echo "version: 32767"; echo "uapi_version: 7"; echo "late_load: true"; echo "runtime_mode: late-load" ;;
  false) echo "version: 32767"; echo "uapi_version: 7"; echo "late_load: false"; echo "runtime_mode: lkm" ;;
  runtime) echo "version: 32767"; echo "late_load: false"; echo "runtime_mode: late-load" ;;
esac
''')
os.chmod(stub, 0o755)

# 坏样本：把 disable_pkg 里的 late-load 门控块删掉（自证测试能抓出回归）
bad = (OUT / 'disable_pkg.sh').read_text()
bad = re.sub(
    r'    # 【临时 root】pm disable 是持久化写入.*?\n    if \[ "\$LATE_LOAD_ROOT" = "1" \]; then\n.*?\n        return 0\n    fi\n',
    '', bad, count=1, flags=re.S)
assert 'LATE_LOAD_ROOT' not in bad, 'bad sample still has gate'
write('disable_pkg_bad.sh', bad.strip())

for f in sorted(OUT.glob('*')):
    if f.is_file():
        n = len(f.read_text().splitlines())
        first = f.read_text().splitlines()[0][:60]
        print('%-32s %3d lines | %s' % (f.name, n, first))
