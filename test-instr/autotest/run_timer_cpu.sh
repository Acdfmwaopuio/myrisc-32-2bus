#!/usr/bin/env bash
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"

# 汇编器的 bin/ 不进版本库，且源码改动会改变它接受的语言（见 run_intr_cpu.sh
# 里的同一段说明）：无条件 make 一次，别拿旧的二进制去汇编。
make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

RTL_DIR="$ROOT/rtl-design"

. "$DIR/rtl_srcs.sh"          # RTL 源文件清单（唯一一份，见该文件头）

echo "== [1/3] 汇编 timer_cpu.asm =="
if ! "$AS" -i "$DIR/timer_cpu.asm" -o "$BUILD/timer_cpu.hex" -f hex; then
    echo "TIMER_CPU RESULT: FAIL (assemble error)"
    exit 1
fi

echo "== [2/3] 编译仿真 =="
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D USE_MULDIV ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s timer_cpu_tb -o "$BUILD/timer_cpu.vvp" \
        "$DIR/timer_cpu_tb.v" "${RTL_SRCS[@]}"; then
    echo "TIMER_CPU RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [3/3] 运行（波形 -> $BUILD/timer_cpu.vcd）=="
cd "$ROOT" || exit 1
python3 "$ROOT/tools/hex2words.py" "$BUILD/timer_cpu.hex" "$BUILD/timer_cpu_words.hex"
TMPDIR="$BUILD" vvp "$BUILD/timer_cpu.vvp" \
    "+hex=$BUILD/timer_cpu_words.hex" "+vcd=$BUILD/timer_cpu.vcd" 2>&1 \
    | tee "$BUILD/timer_cpu.log"

if grep -q "^TIMER_CPU RESULT: PASS" "$BUILD/timer_cpu.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
