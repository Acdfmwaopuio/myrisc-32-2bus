#!/usr/bin/env bash
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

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
