#!/bin/sh
# 打包入口：排除规则 / 权限 / CI 自检全部在 .ci/build_zip.py 一处维护，
# 本地与 .github/workflows/main.yml 共用同一入口（不再各自写 zip 参数）。
exec python3 "$(dirname "$0")/.ci/build_zip.py"
