#!/bin/sh
# cproc + QBE 编译管道 (x86_64)
# 用法: ./build.sh [file.c]
# 默认: test_add.c

set -e

cd "$(dirname "$0")"

SRC="${1:-test_add.c}"
BASE="${SRC%.*}"
CPROC="$(pwd)/../cproc/cproc-qbe"
QBE="$(pwd)/../qbe-1.2/qbe"
# GCC 库路径，按你的系统版本调整
GCC_LIB=/usr/lib/gcc/x86_64-linux-gnu/14
SYS_LIB=/usr/lib/x86_64-linux-gnu
LD_LINUX=/lib64/ld-linux-x86-64.so.2

echo "=== 1. Compile C -> QBE IR ==="
"$CPROC" "$SRC" > "$BASE.ssa"

echo "=== 2. QBE IR -> Assembly ==="
"$QBE" -t amd64_sysv -o "$BASE.s" "$BASE.ssa"

echo "=== 3. Assemble -> Object ==="
as "$BASE.s" -o "$BASE.o"

echo "=== 4. Link -> Executable ==="
ld \
  "$SYS_LIB/crt1.o"   \
  "$SYS_LIB/crti.o"   \
  "$GCC_LIB/crtbegin.o" \
  "$BASE.o"           \
  "$GCC_LIB/crtend.o" \
  "$SYS_LIB/crtn.o"   \
  -L "$GCC_LIB"       \
  -dynamic-linker "$LD_LINUX" \
  -lc                  \
  -o "$BASE"

echo "=== 5. Run ==="
"./$BASE" && rc=0 || rc=$?
echo "exit: $rc"
