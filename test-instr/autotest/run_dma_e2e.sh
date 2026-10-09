#!/usr/bin/env bash
#=============================================================================
# run_dma_e2e.sh -- 端到端：跑整个 SoC，让 CPU 程序真的使用 DMA
#
#   bash test-instr/autotest/run_dma_e2e.sh
#
# 做三件事：
#   1. 汇编 dma_e2e.asm（CPU 程序：填数据 → 故意违规 → 正常搬运 → 收回 → 比对）
#   2. 字节级 hex -> 字级 hex（宽 RAM 是字数组，$readmemh 要字级）
#   3. 编译 dma_e2e_tb.v + rtl-design/*.v 并运行
#
# 与另外两个 DMA 套件的分工：
#   run_dma.sh    组件级（只例化 dma_ctrl + 自带小译码器）
#   run_owner.sh  组件级（只例化北桥 + bus_ctrl_reg）
#   本脚本        **整机级**：CPU + 微码 + 北桥 + 所有设备都真的在跑
#
# 编译开关：-D test 是必须的（regf.v 的复位在 ifdef test 里，没有它寄存器堆
# 起不来）；-D sim 让宽 RAM 清零，读未写过的字不会拿到 x。
#
# 退出码：0 = DMA_E2E RESULT: PASS；1 = 编译错误 / 有失败 / 超时
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"

# 汇编器的 bin/ 不进版本库，且源码改动会改变它接受的语言（lexer.c 修好之后
# "-0x400" 这种负十六进制字面量才可用，本程序全靠它）。无条件 make 一次。
make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

RTL_DIR="$ROOT/rtl-design"

echo "== [1/3] 汇编 dma_e2e.asm =="
if ! "$AS" -i "$DIR/dma_e2e.asm" -o "$BUILD/dma_e2e.hex" -f hex; then
    echo "DMA_E2E RESULT: FAIL (assemble error)"
    exit 1
fi

echo "== [2/3] 编译仿真 =="
. "$DIR/rtl_srcs.sh"          # RTL 源文件清单（唯一一份，见该文件头）
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D sim ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s dma_e2e_tb -o "$BUILD/dma_e2e.vvp" \
        "$DIR/dma_e2e_tb.v" "${RTL_SRCS[@]}"; then
    echo "DMA_E2E RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [3/3] 运行 =="
cd "$ROOT" || exit 1
python3 "$ROOT/tools/hex2words.py" "$BUILD/dma_e2e.hex" "$BUILD/dma_e2e_words.hex"
TMPDIR="$BUILD" vvp "$BUILD/dma_e2e.vvp" \
    "+hex=$BUILD/dma_e2e_words.hex" 2>&1 | tee "$BUILD/dma_e2e.log"

if grep -q "^DMA_E2E RESULT: PASS" "$BUILD/dma_e2e.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
