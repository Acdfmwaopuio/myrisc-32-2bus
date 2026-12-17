#!/usr/bin/env bash
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
LD="$ROOT/tools/assembler/bin/myrisc32-none-abi-ld"

SIM_DEFS="-DUART_NO_TX=1 -DTICK_CYCLES=4000 -DDELAY0_LOOPS=600 -DDELAY1_LOOPS=1200"

echo "== [1/4] 编译 + 汇编 + 链接（复用 threads/build.sh，只多传 CFLAGS）=="
if ! OUT="$BUILD/blink2.hex" CFLAGS="$SIM_DEFS" \
        bash "$ROOT/threads/build.sh" >"$BUILD/blink2_build.log" 2>&1; then
    cat "$BUILD/blink2_build.log" >&2
    echo "BLINK2 RESULT: FAIL (build/link error)"; exit 1
fi
# 段布局必须远低于线程栈顶（TASK0_STACK_TOP = 0x3000），否则线程栈会盖在代码上
# —— 那种错在板上表现为"跑到一半乱跳"。这里只把布局打出来给人看。
sed -n '/段布局/,/^$/p' "$BUILD/blink2_build.log"

python3 "$ROOT/tools/hex2words.py" "$BUILD/blink2.hex" "$BUILD/blink2.words.hex" >/dev/null || {
    echo "BLINK2 RESULT: FAIL (hex2words)"; exit 1; }

echo "== [2/4] 编译仿真 =="
. "$DIR/rtl_srcs.sh"
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D USE_MULDIV ${EXTRA_DEFS:-} -I "$ROOT/rtl-design" \
        -s blink2_tb -o "$BUILD/blink2.vvp" \
        "$DIR/blink2_tb.v" "${RTL_SRCS[@]}"; then
    echo "BLINK2 RESULT: FAIL (compile error)"; exit 1
fi

echo "== [3/4] 运行 =="
cd "$ROOT" || exit 1
TMPDIR="$BUILD" vvp "$BUILD/blink2.vvp" \
    "+hex=$BUILD/blink2.words.hex" 2>&1 | tee "$BUILD/blink2.log"

echo "== [4/4] 结论 =="
if grep -q "^BLINK2 RESULT: PASS" "$BUILD/blink2.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
