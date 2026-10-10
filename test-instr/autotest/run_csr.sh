#!/usr/bin/env bash
#=============================================================================
# run_csr.sh -- CSR 指令（csrr / csrrw）功能回归入口
#
#   bash test-instr/autotest/run_csr.sh
#
# 与 run.sh 同一套流程，换成 test_csr.asm + csr_tb.v：
#   1. 用仓库自带汇编器把 test_csr.asm 汇编成 hex
#   2. 用 iverilog 编译 csr_tb.v + rtl-design/*.v
#   3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
#
# 判据在 csr_tb.v：直接读寄存器堆本体 mem[组号*16+寄存器号]，
# 并比对 ctx_r 的实际跳转轨迹 —— 不看总线、不看控制字。
#
# 退出码：0 = CSR RESULT: PASS；1 = 编译错误/有失败/超时
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"

# 汇编器 bin/ 不进版本库；改了 instruct_def/parser 之后必须重编，
# 否则会拿旧二进制去汇编 csrr、报"未知指令"，而错误信息指不到真正原因。
make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

RTL_DIR="$ROOT/rtl-design"

echo "== [1/3] 汇编 test_csr.asm =="
if ! "$AS" -i "$DIR/test_csr.asm" -o "$BUILD/test_csr.hex" -f hex; then
    echo "CSR RESULT: FAIL (assemble error)"
    exit 1
fi

echo "== [2/3] 编译仿真 =="
DEFS="-D test -D USE_MULDIV ${EXTRA_DEFS:-}"
. "$DIR/rtl_srcs.sh"          # RTL 源文件清单（唯一一份，见该文件头）
if ! TMPDIR="$BUILD" iverilog -g2012 $DEFS -I "$RTL_DIR" \
        -s csr_tb -o "$BUILD/csr.vvp" "$DIR/csr_tb.v" "${RTL_SRCS[@]}"; then
    echo "CSR RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [3/3] 运行 =="
cd "$ROOT" || exit 1
# 宽 RAM 是字数组，$readmemh 要字级 hex：和 run.sh 一样先转一遍
python3 "$ROOT/tools/hex2words.py" "$BUILD/test_csr.hex" "$BUILD/test_csr_words.hex"
TMPDIR="$BUILD" vvp "$BUILD/csr.vvp" \
    "+hex=$BUILD/test_csr_words.hex" "$@" 2>&1 | tee "$BUILD/csr.log"

if grep -q "^CSR RESULT: PASS" "$BUILD/csr.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
