#!/usr/bin/env bash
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
