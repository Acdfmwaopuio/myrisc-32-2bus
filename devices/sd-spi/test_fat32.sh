#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMG="${IMGDIR:-/tmp/fat32img}"
BIN="${TESTBIN:-/tmp/test_fat32}"

echo "== 1/2 造测试镜像 =="
python3 "$DIR/mk_testimg.py" "$IMG"

echo
echo "== 2/2 编译并运行宿主机测试 =="
gcc -Wall -Wextra -std=c11 -I "$DIR" "$DIR/test_fat32_host.c" -o "$BIN"
"$BIN" "$IMG"
