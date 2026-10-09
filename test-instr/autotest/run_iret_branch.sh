#!/usr/bin/env bash
#=============================================================================
# run_iret_branch.sh -- 【iret 返回地址：分支后立即被中断】一键入口
#
#   bash test-instr/autotest/run_iret_branch.sh
#
# 与 run_intr_cpu.sh 同一套流程，换成 iret_branch.asm + iret_branch_tb.v：
#   1. 汇编 iret_branch.asm
#   2. iverilog 编译 iret_branch_tb.v + rtl-design/*.v（-D test -D USE_MULDIV）
#   3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
#
# 这条测试盯的是 cpu_2bus_ver.v 里 iret_addr 的**采样时机**：它与 pcptr 的
# data 在同一个 posedge 更新，所以恒定滞后 PC 一拍。当"跳转生效"的那一拍
# 紧跟着一个中断接受边界时，iret_addr 里留下的是跳转前的 fall-through。
# 修好后 iret_addr 应在中断接受那一拍捕获当时（已更新）的 PC。
#
# 退出码：0 = 4 项检查全过；1 = 有失败/超时/编译错误
# 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
#   build/iret_branch.vcd   波形（含 pc_pointing / mc_mpc / iret_addr / isr_running）
#   build/iret_branch.log   运行日志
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

echo "== [1/3] 汇编 iret_branch.asm =="
if ! "$AS" -i "$DIR/iret_branch.asm" -o "$BUILD/iret_branch.hex" -f hex; then
    echo "IRET_BR RESULT: FAIL (assemble error)"
    exit 1
fi

echo "== [2/3] 编译仿真 =="
. "$DIR/rtl_srcs.sh"          # RTL 源文件清单（唯一一份，见该文件头）
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D USE_MULDIV ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s iret_branch_tb -o "$BUILD/iret_branch.vvp" \
        "$DIR/iret_branch_tb.v" "${RTL_SRCS[@]}"; then
    echo "IRET_BR RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [3/3] 运行（波形 -> $BUILD/iret_branch.vcd）=="
cd "$ROOT" || exit 1
# 宽 RAM 是字数组，$readmemh 要字级 hex：先把汇编器的字节级 hex 转一遍
python3 "$ROOT/tools/hex2words.py" "$BUILD/iret_branch.hex" "$BUILD/iret_branch_words.hex"
TMPDIR="$BUILD" vvp "$BUILD/iret_branch.vvp" \
    "+hex=$BUILD/iret_branch_words.hex" "+vcd=$BUILD/iret_branch.vcd" 2>&1 \
    | tee "$BUILD/iret_branch.log"

if grep -q "^IRET_BR RESULT: PASS" "$BUILD/iret_branch.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
