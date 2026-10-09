#!/usr/bin/env bash
#=============================================================================
# run_intr_cpu.sh -- 【CPU 带中断测试】中断进入 + iret 返回一键入口
#                   （只测中断控制器本身的是 `make intr_ctrl_tb`，两者别混）
#
#   bash test-instr/autotest/run_intr_cpu.sh
#
# 与 run_br.sh 同一套流程，换成 intr_cpu.asm + intr_cpu_tb.v：
#   1. 汇编 intr_cpu.asm
#   2. iverilog 编译 intr_cpu_tb.v + rtl-design/*.v（-D test -D USE_MULDIV）
#   3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
#
# 注意：这个 tb 会自己驱动 SoC 的 exti[4:0] 来制造中断，
#       所以 exti 是 tb 的 reg，不是悬空输入。
#
# 退出码：0 = 7 项检查全过；1 = 有失败/超时/编译错误
# 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
#   build/intr_cpu.vcd   波形
#   build/intr_cpu.log   运行日志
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

echo "== [1/3] 汇编 intr_cpu.asm =="
if ! "$AS" -i "$DIR/intr_cpu.asm" -o "$BUILD/intr_cpu.hex" -f hex; then
    echo "INTR_CPU RESULT: FAIL (assemble error)"
    exit 1
fi

echo "== [2/3] 编译仿真 =="
. "$DIR/rtl_srcs.sh"          # RTL 源文件清单（唯一一份，见该文件头）
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D USE_MULDIV ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s intr_cpu_tb -o "$BUILD/intr_cpu.vvp" "$DIR/intr_cpu_tb.v" "${RTL_SRCS[@]}"; then
    echo "INTR_CPU RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [3/3] 运行（波形 -> $BUILD/intr_cpu.vcd）=="
cd "$ROOT" || exit 1
# 宽 RAM 是字数组，$readmemh 要字级 hex：先把汇编器的字节级 hex 转一遍
python3 "$ROOT/tools/hex2words.py" "$BUILD/intr_cpu.hex" "$BUILD/intr_cpu_words.hex"
TMPDIR="$BUILD" vvp "$BUILD/intr_cpu.vvp" \
    "+hex=$BUILD/intr_cpu_words.hex" "+vcd=$BUILD/intr_cpu.vcd" 2>&1 \
    | tee "$BUILD/intr_cpu.log"

if grep -q "^INTR_CPU RESULT: PASS" "$BUILD/intr_cpu.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
