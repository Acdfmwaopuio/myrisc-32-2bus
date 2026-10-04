#!/usr/bin/env bash
# FAT32 只读层的宿主机测试（不需要板子、不需要 SD 卡）
#
#   bash devices/sd-spi/test_fat32.sh
#
# 干两件事：造测试镜像 -> 用 gcc 编同一份 fat32.h 跑断言。
# 为什么要这么做见 test_fat32_host.c 的文件头。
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
