#!/usr/bin/env bash
#=============================================================================
# run_uart_irq.sh -- 【UART TX 水位中断（复位值=排空）】端到端一键入口
#
#   bash test-instr/autotest/run_uart_irq.sh
#
# 测的是横跨四个模块的一条链，而不是单个组件：
#   写 uart DATA -> TX FIFO 排空（TXWMK 复位值 = 2047 = 排空）
#   -> uart_dev.irq_tx（电平）-> irq_map[5] -> intr_ctrl 挂 irqs[5]
#   -> CPU 进 ISR @0x100 -> ISR 写 0x3F4 + W1C 清挂起 -> iret 返回 -> 不重入
#   （程序把这一源配成上跳沿触发，否则电平在"FIFO 仍空"时会重入）
#
# 与 run_uart.sh 的分工：
#   * run_uart.sh      = uart_dev 组件级（总线从机 + FIFO + 环回），**不含 SoC**；
#   * run_uart_irq.sh  = 本文件，整颗 SoC + 微码 + intr_ctrl，只为一个事件通路上板
#                        之前把那根线验穿。
#
# 与 run_intr_cpu.sh 的差别：
#   * 那个 tb 用 exti[0]/[1] 手工注入中断、关注 iret 返回地址；
#   * 这个 tb **不驱动 exti**：中断来自 UART 自己的 TX 水位，关注"水位电平→向量
#     →ISR"，以及"配成上跳沿后 W1C 不重入"。
#
# 退出码：0 = 8 项全过；1 = 有失败/超时/编译错误
# 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
#   build/uart_tx_irq.vcd   波形
#   build/uart_tx_irq.log   运行日志
#=============================================================================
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
