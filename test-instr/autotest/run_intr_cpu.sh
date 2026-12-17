#!/usr/bin/env bash
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"

make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

RTL_DIR="$ROOT/rtl-design"

echo "== [1/3] 汇编 intr_cpu.asm =="
if ! "$AS" -i "$DIR/intr_cpu.asm" -o "$BUILD/intr_cpu.hex" -f hex; then
    echo "INTR_CPU RESULT: FAIL (assemble error)"
    exit 1
fi

echo "== [2/3] 编译仿真 =="
. "$DIR/rtl_srcs.sh"          # RTL 源文件清单（唯一一份，见该文件头）
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D USE_MULDIV ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s intr_cpu_tb -o "$BUILD/intr_cpu.vvp" "$DIR/intr_cpu_tb.v" "${RTL_SRCS[@]}"; then
    echo "INTR_CPU RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [3/3] 运行（波形 -> $BUILD/intr_cpu.vcd）=="
cd "$ROOT" || exit 1
# 宽 RAM 是字数组，$readmemh 要字级 hex：先把汇编器的字节级 hex 转一遍
python3 "$ROOT/tools/hex2words.py" "$BUILD/intr_cpu.hex" "$BUILD/intr_cpu_words.hex"
TMPDIR="$BUILD" vvp "$BUILD/intr_cpu.vvp" \
    "+hex=$BUILD/intr_cpu_words.hex" "+vcd=$BUILD/intr_cpu.vcd" 2>&1 \
    | tee "$BUILD/intr_cpu.log"

if grep -q "^INTR_CPU RESULT: PASS" "$BUILD/intr_cpu.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
