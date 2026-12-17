#!/usr/bin/env bash
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"

make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

RTL_DIR="$ROOT/rtl-design"

echo "== [1/3] 汇编 test_ir.asm =="
if ! "$AS" -i "$DIR/test_ir.asm" -o "$BUILD/test_ir.hex" -f hex; then
    echo "AUTOTEST RESULT: FAIL (assemble error)"
    exit 1
fi

echo "== [2/3] 编译仿真 =="
# EXTRA_DEFS：给 A/B 实验透传额外的 -D，不改脚本本身。例：
#   EXTRA_DEFS="-D BUS_PIPE" bash test-instr/autotest/run.sh
# 注意它和下面这行的 -D 一样是传给 iverilog 的，所以只放**综合期开关**。
DEFS="-D test -D USE_MULDIV ${EXTRA_DEFS:-}"
. "$DIR/rtl_srcs.sh"          # RTL 源文件清单（唯一一份，见该文件头）
if ! TMPDIR="$BUILD" iverilog -g2012 $DEFS -I "$RTL_DIR" \
        -s autotest_tb -o "$BUILD/autotest.vvp" "$DIR/tb.v" "${RTL_SRCS[@]}"; then
    echo "AUTOTEST RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [3/3] 运行（波形 -> $BUILD/autotest.vcd）=="
cd "$ROOT" || exit 1
# 额外参数透传给 vvp，例如： bash run.sh +ipc_trace
# 宽 RAM 是字数组，$readmemh 要字级 hex：先把汇编器的字节级 hex 转一遍
python3 "$ROOT/tools/hex2words.py" "$BUILD/test_ir.hex" "$BUILD/test_ir_words.hex"
TMPDIR="$BUILD" vvp "$BUILD/autotest.vvp" \
    "+hex=$BUILD/test_ir_words.hex" "+vcd=$BUILD/autotest.vcd" "$@" 2>&1 \
    | tee "$BUILD/autotest.log"

if grep -q "^AUTOTEST RESULT: PASS" "$BUILD/autotest.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
