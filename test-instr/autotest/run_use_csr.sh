#!/usr/bin/env bash
#=============================================================================
# run_use_csr.sh -- 用寄存器组（CSR 0 = CTX）做上下文的抢占式多线程
#
#   bash test-instr/autotest/run_use_csr.sh
#
# 它验的是整条链：cproc -> qbe -> 汇编器 -> ld 链 6 个目标文件 -> 微码 CPU
#                -> 定时器中断 -> **swctx 切组** -> 用户串口 uart1_tx
#
# 和 run_blink2.sh 的关系
# ----------------------
#   blink2 验的是 handwr/ 那条路（线程管理器自己存 15 个寄存器，靠 LED 看节奏）。
#   这里验的是 threads/use_csr/ 那条路：ISR **一条寄存器都不存**，现场全靠
#   切寄存器组保住。出错的形态完全不同 —— 那边丢一个寄存器会表现为"周期乱"，
#   这边丢现场会表现为"字母不再交替"。
#
# 什么时候要带 USE_USART 和那几个 uart/fifo 源文件
# ------------------------------------------------
#   rtl_srcs.sh 那份清单**故意不含** devices/std-uart/ 和 devices/fifo/
#   （只有 -D USE_USART / -D DBG 时才例化）。本程序**要用真串口**（这是它的
#   可见输出），所以这里自己把 5 个文件追加进去并打开宏 —— 反过来，
#   run_blink2.sh 是关掉 TX（-DUART_NO_TX）跑的，别照抄错。
#
# 时间被压缩：板上时间片 1ms（27000 拍）、忙等 1<<18 圈；仿真里用 -D 改成
# 300 拍 / 几百圈，否则一个字符都发不完。**这份源码就是上板那一份**，只是多了 -D。
#
# 退出码：0 = USE_CSR RESULT: PASS；1 = 编译/汇编/链接/仿真失败或有 FAIL
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

# 仿真参数：时间片压到 20000 拍、忙等几百圈（板上是 540000 拍 / 1<<18 圈）。
# ⚠ 时间片**不能**压到和一次切换同量级：切换里有一次 C 调用 + 4 次 MMIO，
#   实测约 380 拍。压到 300 拍时 CPU 几乎全在 ISR 里，线程一步都走不动
#   （实测 400 万拍只各跑 2 轮）。20000 拍下内核占比约 2%。
SIM_DEFS="-DTICK_CYCLES=20000 -DTH0_LOOPS=2000 -DTH1_LOOPS=1000"

echo "== [1/4] 编译 + 汇编 + 链接（threads/use_csr 的 Makefile，只多传 CFLAGS）=="
# ⚠ **必须 build 到别的目录**：threads/use_csr/build/ 里那份是给人下载上板的。
#   仿真参数混进去，人下次 `make` 会"无事可做"、把仿真版刷到板子上。
#   （踩过：TICK_CYCLES=20000 的那份被刷上去，板上只看到 th1 的 C/D。）
SIM_BUILD="$BUILD/use_csr_sim"
HEX_SRC="$SIM_BUILD/use_csr.hex"
if ! CFLAGS="$SIM_DEFS" BUILD="$SIM_BUILD" \
        make -C "$ROOT/threads/use_csr" >"$BUILD/use_csr_build.log" 2>&1; then
    cat "$BUILD/use_csr_build.log" >&2
    echo "USE_CSR RESULT: FAIL (build/link error)"; exit 1
fi
# 段布局必须远低于线程栈（0x2800），否则线程栈会盖在代码上 ——
# 那种错在板上表现为"跑到一半乱跳"。这里只把布局打出来给人看。
sed -n '/段布局/,/^$/p' "$BUILD/use_csr_build.log"

cp -f "$HEX_SRC" "$BUILD/use_csr.hex"
python3 "$ROOT/tools/hex2words.py" "$BUILD/use_csr.hex" "$BUILD/use_csr.words.hex" >/dev/null || {
    echo "USE_CSR RESULT: FAIL (hex2words)"; exit 1; }

echo "== [2/4] 编译仿真 =="
. "$DIR/rtl_srcs.sh"
# 程序要用真串口，所以把 std-uart/fifo 补进源清单（见文件头说明）。
UART_SRCS=(
  "$ROOT/devices/std-uart/uart_rx_std_impl.v"
  "$ROOT/devices/std-uart/uart_tx_std_impl.v"
  "$ROOT/devices/std-uart/uart_dev.v"
  "$ROOT/devices/fifo/fifo_ctrl.v"
  "$ROOT/devices/fifo/dual_port_mem.v"
)
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D USE_MULDIV -D USE_USART ${EXTRA_DEFS:-} \
        -I "$ROOT/rtl-design" \
        -s use_csr_tb -o "$BUILD/use_csr.vvp" \
        "$DIR/use_csr_tb.v" "${RTL_SRCS[@]}" "${UART_SRCS[@]}"; then
    echo "USE_CSR RESULT: FAIL (compile error)"; exit 1
fi

echo "== [3/4] 运行 =="
cd "$ROOT" || exit 1
TMPDIR="$BUILD" vvp "$BUILD/use_csr.vvp" \
    "+hex=$BUILD/use_csr.words.hex" 2>&1 | tee "$BUILD/use_csr.log"

echo "== [4/4] 结论 =="
if grep -q "^USE_CSR RESULT: PASS" "$BUILD/use_csr.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
