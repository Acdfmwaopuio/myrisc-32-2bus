#!/usr/bin/env bash
#=============================================================================
# run_ramwin.sh -- wide_ram + ram_win_adapter 的单独回归入口
#
#   bash test-instr/autotest/run_ramwin.sh
#
# 编译并运行 ram_win_tb：
#   * 被测：rtl-design/wide_ram.v + rtl-design/ram_win_adapter.v
#   * 参考：legacy/handshake_bus_ram_64K.v（原字节串行实现，已移入 legacy）
#     —— 同一组总线激励同时打给两边，读回窗口必须逐位相同
#
# 从仓库根运行：参考实现里的 virt_sram 会 $readmemh("/tmp/main.hex")，
# 虽然是相对/绝对路径无所谓，但保持和其它 autotest 一样的运行方式。
#
# 退出码：0 = RAMWIN RESULT: PASS；1 = 编译错误/有失败/超时
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

RTL_DIR="$ROOT/rtl-design"
LEG_DIR="$ROOT/legacy"

echo "== [1/2] 编译仿真 =="
if ! TMPDIR="$BUILD" iverilog -g2012 -D test ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s ram_win_tb -o "$BUILD/ram_win.vvp" \
        "$DIR/ram_win_tb.v" "$RTL_DIR/ram_win_adapter.v" "$RTL_DIR/wide_ram.v" \
        "$LEG_DIR/handshake_bus_ram_64K.v" "$LEG_DIR/virt_sram.v"; then
    echo "RAMWIN RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [2/2] 运行 =="
cd "$ROOT" || exit 1
TMPDIR="$BUILD" vvp "$BUILD/ram_win.vvp" 2>&1 | tee "$BUILD/ram_win.log"

if grep -q "^RAMWIN RESULT: PASS" "$BUILD/ram_win.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
