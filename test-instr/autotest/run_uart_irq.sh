#!/usr/bin/env bash
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
RTL_DIR="$ROOT/rtl-design"

make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

echo "== [1/3] 汇编 uart_tx_irq.asm =="
if ! "$AS" -i "$DIR/uart_tx_irq.asm" -o "$BUILD/uart_tx_irq.hex" -f hex; then
    echo "UART_IRQ RESULT: FAIL (assemble error)"
    exit 1
fi

echo "== [2/3] 编译仿真 =="
. "$DIR/rtl_srcs.sh"          # CPU 级公共 RTL 清单（不含 uart/fifo，见该文件头）
# rtl_srcs.sh 的说明：要用片上串口就自己把文件追加进来，别把宏打开半截。
UART_SRCS=(
  "$ROOT/devices/std-uart/uart_rx_std_impl.v"
  "$ROOT/devices/std-uart/uart_tx_std_impl.v"
  "$ROOT/devices/std-uart/uart_dev.v"
  "$ROOT/devices/fifo/fifo_ctrl.v"
  "$ROOT/devices/fifo/dual_port_mem.v"
)
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D USE_MULDIV -D USE_USART \
        ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s uart_tx_irq_tb -o "$BUILD/uart_tx_irq.vvp" \
        "$DIR/uart_tx_irq_tb.v" "${RTL_SRCS[@]}" "${UART_SRCS[@]}"; then
    echo "UART_IRQ RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [3/3] 运行（波形 -> $BUILD/uart_tx_irq.vcd）=="
cd "$ROOT" || exit 1
# 宽 RAM 是字数组，$readmemh 要字级 hex：先把汇编器的字节级 hex 转一遍
python3 "$ROOT/tools/hex2words.py" "$BUILD/uart_tx_irq.hex" "$BUILD/uart_tx_irq_words.hex"
TMPDIR="$BUILD" vvp "$BUILD/uart_tx_irq.vvp" \
    "+hex=$BUILD/uart_tx_irq_words.hex" "+vcd=$BUILD/uart_tx_irq.vcd" 2>&1 \
    | tee "$BUILD/uart_tx_irq.log"

if grep -q "^UART_IRQ RESULT: PASS" "$BUILD/uart_tx_irq.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
