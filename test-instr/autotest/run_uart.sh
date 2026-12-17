#!/usr/bin/env bash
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
