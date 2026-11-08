#!/usr/bin/env bash
#=============================================================================
# run_uart.sh -- 新串口设备 uart_dev 的组件级测试
#
#   bash test-instr/autotest/run_uart.sh
#
# 只编译串口那几个文件，**不碰 CPU / 微码 / 北桥 / soc**：
#   * 被测：devices/std-uart/uart_dev.v
#   * 串口本体：devices/std-uart/uart_rx_std_impl.v + uart_tx_std_impl.v
#               （与硬件调试模块 DM 共用的同一份实现）
#   * RX/TX FIFO：devices/fifo/fifo_ctrl.v + dual_port_mem.v
#                 （TX、RX 各一块，2048 字节存储 / 2047 可用）
#
# tb 用**环回**（tx 接回 rx）来验：写一个字节进总线 → 从串口绕一圈 → 读回来。
#
# 退出码：0 = UART RESULT: PASS；1 = 编译错误/有失败/超时
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

echo "== [1/2] 编译仿真 =="
if ! TMPDIR="$BUILD" iverilog -g2012 -D sim -I "$ROOT/devices/std-uart" \
        -s uart_dev_tb -o "$BUILD/uart_dev.vvp" \
        "$DIR/uart_dev_tb.v" \
        "$ROOT/devices/std-uart/uart_dev.v" \
        "$ROOT/devices/std-uart/uart_rx_std_impl.v" \
        "$ROOT/devices/std-uart/uart_tx_std_impl.v" \
        "$ROOT/devices/fifo/fifo_ctrl.v" \
        "$ROOT/devices/fifo/dual_port_mem.v"; then
    echo "UART RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [2/2] 运行 =="
cd "$ROOT" || exit 1
TMPDIR="$BUILD" vvp "$BUILD/uart_dev.vvp" 2>&1 | tee "$BUILD/uart.log"

if grep -q "^UART RESULT: PASS" "$BUILD/uart.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
