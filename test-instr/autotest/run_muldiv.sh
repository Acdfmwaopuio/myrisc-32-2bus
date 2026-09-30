#!/usr/bin/env bash
#=============================================================================
# run_muldiv.sh -- 乘除法单独测试一键入口
#
#   bash test-instr/autotest/run_muldiv.sh
#
# 与 run.sh 同一套流程，只是换成 muldiv.asm + muldiv_tb.v：
#   1. 汇编 muldiv.asm
#   2. iverilog 编译 muldiv_tb.v + rtl-design/*.v（-D test -D USE_MULDIV）
#   3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
#
# 退出码：0 = 6 条乘除全过；1 = 有失败/编译错误
# 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
#   build/muldiv.vcd   波形
#   build/muldiv.log   运行日志
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"

# 汇编器的 bin/ 不进版本库，而且源码改动会改变它接受的语言：lexer.c 修好之后
# "-0x800" 这种负十六进制字面量才可用，而新内存图（doc/dma-design.md §3）的
# 程序全靠这种写法。这里无条件 make 一次 —— 已是最新时几乎零开销，改了源码
# 就自动重编。不这么做就会出现"改了 lexer.c 却拿旧二进制去汇编"，
# 失败信息完全指不到真正的原因。
make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

RTL_DIR="$ROOT/rtl-design"

# 与根 Makefile 的 rtl_srcs 保持一致（不含板级顶层/测试台）
RTL_FILES="instruction_decoder.v pcptr.v cpu_2bus_ver.v instr_reg.v regf.v \
           mcode_ctrl_v2.v soc_v2.v intr_ctrl.v north_bridge_v2.v gpio_reg.v \
           bus_ctrl_reg.v dma_ctrl.v \
           alu.v div32.v mul32.v wide_ram.v ram_win_adapter.v"

echo "== [1/3] 汇编 muldiv.asm =="
if ! "$AS" -i "$DIR/muldiv.asm" -o "$BUILD/muldiv.hex" -f hex; then
    echo "MULDIV RESULT: FAIL (assemble error)"
    exit 1
fi

echo "== [2/3] 编译仿真 =="
srcs=()
for f in $RTL_FILES; do srcs+=("$RTL_DIR/$f"); done
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D USE_MULDIV -I "$RTL_DIR" \
        -s muldiv_tb -o "$BUILD/muldiv.vvp" "$DIR/muldiv_tb.v" "${srcs[@]}"; then
    echo "MULDIV RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [3/3] 运行（波形 -> $BUILD/muldiv.vcd）=="
cd "$ROOT" || exit 1
# 宽 RAM 是字数组，$readmemh 要字级 hex：先把汇编器的字节级 hex 转一遍
python3 "$ROOT/tools/hex2words.py" "$BUILD/muldiv.hex" "$BUILD/muldiv_words.hex"
TMPDIR="$BUILD" vvp "$BUILD/muldiv.vvp" \
    "+hex=$BUILD/muldiv_words.hex" "+vcd=$BUILD/muldiv.vcd" 2>&1 \
    | tee "$BUILD/muldiv.log"

if grep -q "^MULDIV RESULT: PASS" "$BUILD/muldiv.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
