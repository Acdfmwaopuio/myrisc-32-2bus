#!/usr/bin/env bash
#=============================================================================
# run_blink2.sh -- 两个线程、两颗 LED、不同间隔：从 C 一路跑到 ODR 引脚
#
#   bash test-instr/autotest/run_blink2.sh
#
# 它验的是整条链：cproc -> qbe -> 汇编器 -> **ld 链两个目标文件** -> 微码 CPU
#                -> 定时器中断 -> 上下文切换 -> 北桥 -> gpio_reg.odr0 -> LED
#
# 和别的 run_*.sh 最大的不同：**程序由两个 .mo 链成**
# ----------------------------------------------------------------------
#   threads/blink2.c  ->  blink2.mo   （crt0 + main + sched_switch + 任务体）
#   threads/kernel.s  ->  kernel.mo   （sched_entry / sched_start / restore_tail）
#   ld 把两个链在一起。这条路径在本仓库**曾经完全不通**：
#     * qbe 后端给函数标签不发 .globl  -> C 的函数在汇编那个 .o 里未定义
#     * 汇编器 pass1 的指令跳读把 "指令后面的 .globl" 当操作数吃掉
#       -> 汇编自己声明的 .globl 也失效（`jal` 下一行的 `.globl sched_entry`）
#   两者都已修（见 myrisc32/emit.c 与 assembler/src/lexer.h 的 IS_DIRECTIVE）。
#   本脚本就是这条路径的回归。
#
# 时间被压缩：板上一时间片 = 1ms（27000 拍），仿真里用 -D 改成 200 拍，
# 否则跑几个翻转就是几千万拍。**这份 C 源码就是上板那一份**，只是多了 -D。
#
# 退出码：0 = BLINK2 RESULT: PASS；1 = 编译/汇编/链接/仿真失败或有 FAIL
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
LD="$ROOT/tools/assembler/bin/myrisc32-none-abi-ld"

# 仿真参数：圈数压小（delay_loops 在仿真里约 70 拍/圈），时间片 200 拍。
# ⚠ 比值必须是 2:1 —— blink2_tb.v 钉的就是这个比值，不是绝对拍数。
#
# ⚠⚠ **必须带 -DUART_NO_TX**：rtl_srcs.sh 这份清单**不含 devices/std-uart/**
#   （soc_v2.v 只在 `ifdef USE_USART` 时才例化它，而这些 runner 都不定义那个宏）。
#   于是 UART_STAT 落到北桥的未译码空洞、读回恒 0 ——
#   `uart_putc` 里的 `while (!(UART_STAT & TX_READY))` **永远出不来**，
#   task0 在第一次 uart_report() 就死住，灯只翻一次。
#   （这就是这套 tb "从来没绿过"的真正原因 —— 不是 LED 节奏不对。）
#   带上 UART_NO_TX 后 uart_* 全变成空操作，程序才真的在跑。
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
