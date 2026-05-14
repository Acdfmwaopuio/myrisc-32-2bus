#!/bin/bash
# cputb-dbgr-v2 功能测试
# 用法: bash tbs/debugger-v2/test_dbgr.sh

set -e

FIFO=/tmp/debugger.fifo
SIM=/tmp/sim_v2.txt
MYRISC=/home/user/srcs/myrisc-32

# 清理
pkill -9 -x vvp 2>/dev/null || true
rm -f "$FIFO" "$SIM"

echo "=== 1. 编译 ==="
cd "$MYRISC"
iverilog -D test -g2012 -s cputb_dbgr -o /tmp/cputb_dbgr \
  instruction_decoder.v pcptr.v cpu_main.v instr_reg.v regf.v mcode_ctrl_v2.v \
  soc.v north_bridge.v alu.v div32.v mul32.v handshake_bus_ram_64K.v \
  virt_sram.v intr_ctrl.v devices/usart/usart-controller.v \
  devices/usart/usart-tx.v devices/usart/usart-rx.v \
  devices/virt-usart-term/virt-term.v tbs/debugger-v2/tb.v

echo "=== 2. 创建 FIFO ==="
mkfifo "$FIFO"

echo "=== 3. 从项目目录启动仿真 ==="
cd "$MYRISC"
vvp /tmp/cputb_dbgr > "$SIM" 2>&1 &
SIM_PID=$!
sleep 3

echo ""
echo "========================================="
echo "  测试用例"
echo "========================================="

# ---- test 1: help ----
echo ""
echo "--- [1] help ---"
echo "help" > "$FIFO"
sleep 0.3

# ---- test 2: cycle ----
echo ""
echo "--- [2] cycle=10 ---"
echo "cycle=10" > "$FIFO"
sleep 0.3

# ---- test 3: exec (single step) ----
echo ""
echo "--- [3] exec=1 (execute 1 inst, expect PC → 0x0004) ---"
echo "exec=1" > "$FIFO"
sleep 0.3

# ---- test 4: exec=2 (advance further) ----
echo ""
echo "--- [4] exec=2 (execute 2 more, expect PC → 0x000C) ---"
echo "exec=2" > "$FIFO"
sleep 0.3

# ---- test 5: jmp to=0x20 ----
echo ""
echo "--- [5] jmp to=0x20 (run until PC=0x20) ---"
echo "jmp to=0x20" > "$FIFO"
sleep 0.5

# ---- test 6: dump reg ----
echo ""
echo "--- [6] dump reg ---"
echo "dump reg" > "$FIFO"
sleep 0.3

# ---- test 7: dump mem ----
echo ""
echo "--- [7] dump mem addr=0 cnt=4 ---"
echo "dump mem addr=0 cnt=4" > "$FIFO"
sleep 0.3

# ---- test 8: write reg + dump single reg ----
echo ""
echo "--- [8] write reg idx=5 val=0xDEAD + dump reg idx=5 ---"
echo "write reg idx=5 val=57005" > "$FIFO"
sleep 0.2
echo "dump reg idx=5" > "$FIFO"
sleep 0.2

# ---- test 9: breakpoint ----
echo ""
echo "--- [9] break set 12 + break list ---"
echo "break set 12" > "$FIFO"
sleep 0.2
echo "break list" > "$FIFO"
sleep 0.2

# ---- test 10: reset + re-check ----
echo ""
echo "--- [10] reset + dump reg ---"
echo "reset" > "$FIFO"
sleep 0.5
echo "dump reg" > "$FIFO"
sleep 0.3

# ---- test 11: quit ----
echo ""
echo "--- [11] quit ---"
echo "quit" > "$FIFO"
sleep 0.3

echo ""
echo "=== 4. 仿真输出 ==="
echo "========================================="
cat "$SIM"

echo ""
echo "=== 5. 清理 ==="
kill "$SIM_PID" 2>/dev/null || true
wait "$SIM_PID" 2>/dev/null || true
rm -f "$FIFO"
echo "Done."
