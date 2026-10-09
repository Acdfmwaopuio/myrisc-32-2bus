#!/usr/bin/env bash
#=============================================================================
# run_dma.sh -- dma_ctrl（DMA 控制器原型）的组件级回归入口
#
#   bash test-instr/autotest/run_dma.sh
#
# 编译并运行 dma_tb：
#   * 被测：rtl-design/dma_ctrl.v
#   * 真实从机：rtl-design/wide_ram.v + ram_win_adapter.v（内存，窗口语义）
#               devices/gpio_reg.v（虚拟 GPIO 的真设备）
#   * 不需要 CPU / 微码 / 汇编器，也不碰 soc_v2 / 北桥 / 内存图
#
# -D sim 是给 wide_ram 的：它在 initial 里清零，否则没写过的字读到 x。
# （dma_tb 自己也会清一遍，这里是双保险。）
#
# 退出码：0 = DMA RESULT: PASS；1 = 编译错误/有失败/超时
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

RTL_DIR="$ROOT/rtl-design"

echo "== [1/2] 编译仿真 =="
if ! TMPDIR="$BUILD" iverilog -g2012 -D sim ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s dma_tb -o "$BUILD/dma.vvp" \
        "$DIR/dma_tb.v" \
        "$RTL_DIR/dma_ctrl.v" "$RTL_DIR/wide_ram.v" \
        "$RTL_DIR/ram_win_adapter.v" "$ROOT/devices/gpio_reg.v"; then
    echo "DMA RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [2/2] 运行 =="
cd "$ROOT" || exit 1
TMPDIR="$BUILD" vvp "$BUILD/dma.vvp" 2>&1 | tee "$BUILD/dma.log"

if grep -q "^DMA RESULT: PASS" "$BUILD/dma.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
