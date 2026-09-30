#!/usr/bin/env bash
#=============================================================================
# run_intr.sh -- 中断进入 + 中断返回(iret) 单独测试一键入口
#
#   bash test-instr/autotest/run_intr.sh
#
# 与 run_br.sh 同一套流程，换成 intr.asm + intr_tb.v：
#   1. 汇编 intr.asm
#   2. iverilog 编译 intr_tb.v + rtl-design/*.v（-D test -D USE_MULDIV）
#   3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
#
# 注意：这个 tb 会自己驱动 SoC 的 exti[4:0] 来制造中断，
#       所以 exti 是 tb 的 reg，不是悬空输入。
#
# 退出码：0 = 7 项检查全过；1 = 有失败/超时/编译错误
# 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
#   build/intr.vcd   波形
#   build/intr.log   运行日志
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
           alu.v div32.v mul32.v handshake_bus_ram_64K.v virt_sram.v"

echo "== [1/3] 汇编 intr.asm =="
if ! "$AS" -i "$DIR/intr.asm" -o "$BUILD/intr.hex" -f hex; then
    echo "INTR RESULT: FAIL (assemble error)"
    exit 1
fi

echo "== [2/3] 编译仿真 =="
srcs=()
for f in $RTL_FILES; do srcs+=("$RTL_DIR/$f"); done
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D USE_MULDIV -I "$RTL_DIR" \
        -s intr_tb -o "$BUILD/intr.vvp" "$DIR/intr_tb.v" "${srcs[@]}"; then
    echo "INTR RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [3/3] 运行（波形 -> $BUILD/intr.vcd）=="
cd "$ROOT" || exit 1
TMPDIR="$BUILD" vvp "$BUILD/intr.vvp" \
    "+hex=$BUILD/intr.hex" "+vcd=$BUILD/intr.vcd" 2>&1 \
    | tee "$BUILD/intr.log"

if grep -q "^INTR RESULT: PASS" "$BUILD/intr.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
