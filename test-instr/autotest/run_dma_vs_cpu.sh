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

echo "== [1/3] 汇编 dma_vs_cpu.asm =="
if ! "$AS" -i "$DIR/dma_vs_cpu.asm" -o "$BUILD/dma_vs_cpu.hex" -f hex; then
    echo "DMA_VS_CPU RESULT: FAIL (assemble error)"
    exit 1
fi

echo "== [2/3] 编译仿真 =="
. "$DIR/rtl_srcs.sh"          # RTL 源文件清单（唯一一份，见该文件头）
if ! TMPDIR="$BUILD" iverilog -g2012 -D test ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s dma_vs_cpu_tb -o "$BUILD/dma_vs_cpu.vvp" \
        "$DIR/dma_vs_cpu_tb.v" "${RTL_SRCS[@]}"; then
    echo "DMA_VS_CPU RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [3/3] 运行 =="
cd "$ROOT" || exit 1
python3 "$ROOT/tools/hex2words.py" "$BUILD/dma_vs_cpu.hex" "$BUILD/dma_vs_cpu_words.hex"
TMPDIR="$BUILD" vvp "$BUILD/dma_vs_cpu.vvp" \
    "+hex=$BUILD/dma_vs_cpu_words.hex" 2>&1 | tee "$BUILD/dma_vs_cpu.log"

if grep -q "^DMA_VS_CPU RESULT: PASS" "$BUILD/dma_vs_cpu.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
