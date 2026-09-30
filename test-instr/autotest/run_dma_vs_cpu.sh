#!/usr/bin/env bash
#=============================================================================
# run_dma_vs_cpu.sh -- CPU 搬 RAM->GPIO 的拍数基线（DMA 的对照组）
#
#   bash test-instr/autotest/run_dma_vs_cpu.sh
#
# 做三件事：
#   1. 汇编 dma_vs_cpu.asm（CPU 版拷贝循环）
#   2. 字节级 hex -> 字级 hex（宽 RAM 是字数组，$readmemh 要字级）
#   3. 编译 dma_vs_cpu_tb.v + rtl-design/*.v 并运行，量出拍/样本
#
# 配套：dma_tb.v + run_dma.sh 量的是 DMA 侧（6.00 拍/样本）。
#       本脚本量的是 CPU 侧（仿真基线 54.00 拍/样本）。
#       两者合起来就是 doc/dma-design.md §9.5 的那张表。
#
# 退出码：0 = DMA_VS_CPU RESULT: PASS；1 = 编译错误 / 有失败 / 超时
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
RTL_DIR="$ROOT/rtl-design"

# 与根 Makefile 的 rtl_srcs 保持一致（不含板级顶层/测试台）
RTL_FILES="instruction_decoder.v pcptr.v cpu_2bus_ver.v instr_reg.v regf.v \
           mcode_ctrl_v2.v soc_v2.v intr_ctrl.v north_bridge_v2.v gpio_reg.v \
           alu.v div32.v mul32.v wide_ram.v ram_win_adapter.v"

echo "== [1/3] 汇编 dma_vs_cpu.asm =="
if ! "$AS" -i "$DIR/dma_vs_cpu.asm" -o "$BUILD/dma_vs_cpu.hex" -f hex; then
    echo "DMA_VS_CPU RESULT: FAIL (assemble error)"
    exit 1
fi

echo "== [2/3] 编译仿真 =="
srcs=()
for f in $RTL_FILES; do srcs+=("$RTL_DIR/$f"); done
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -I "$RTL_DIR" \
        -s dma_vs_cpu_tb -o "$BUILD/dma_vs_cpu.vvp" \
        "$DIR/dma_vs_cpu_tb.v" "${srcs[@]}"; then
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
