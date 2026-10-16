#!/usr/bin/env bash
#=============================================================================
# run_sdram.sh -- SDRAM 设备（北桥设备 11/12）CPU 级端到端测试一键入口
#
#   bash test-instr/autotest/run_mem.sh
#
# 与 run_muldiv.sh 同一套流程，换成 sdram.asm + sdram_tb.v：
#   1. 汇编 sdram.asm
#   2. iverilog 编译 sdram_tb.v + rtl-design/*.v（-D test -D USE_MULDIV）
#   3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
#
# 退出码：0 = 全过；1 = 有失败/超时/编译错误
# 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
#   build/sdram.vcd   波形
#   build/sdram.log   运行日志
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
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

echo "== [1/3] 汇编 sdram.asm =="
if ! "$AS" -i "$DIR/sdram.asm" -o "$BUILD/sdram.hex" -f hex; then
    echo "SDRAM RESULT: FAIL (assemble error)"
    exit 1
fi

echo "== [2/3] 编译仿真 =="
. "$DIR/rtl_srcs.sh"          # RTL 源文件清单（唯一一份，见该文件头）
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D USE_MULDIV ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s sdram_tb -o "$BUILD/sdram.vvp" "$DIR/sdram_tb.v" \
        "$ROOT/devices/sdram/sdr_model.v" "${RTL_SRCS[@]}"; then
    echo "SDRAM RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [3/3] 运行（波形 -> $BUILD/sdram.vcd）=="
cd "$ROOT" || exit 1
# 宽 RAM 是字数组，$readmemh 要字级 hex：先把汇编器的字节级 hex 转一遍
python3 "$ROOT/tools/hex2words.py" "$BUILD/sdram.hex" "$BUILD/sdram_words.hex"
TMPDIR="$BUILD" vvp "$BUILD/sdram.vvp" \
    "+hex=$BUILD/sdram_words.hex" "+vcd=$BUILD/sdram.vcd" 2>&1 \
    | tee "$BUILD/sdram.log"

if grep -q "^SDRAM RESULT: PASS" "$BUILD/sdram.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
