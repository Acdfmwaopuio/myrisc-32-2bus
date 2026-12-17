#!/usr/bin/env bash
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

RTL_DIR="$ROOT/rtl-design"

echo "== [1/2] 编译仿真 =="
if ! TMPDIR="$BUILD" iverilog -g2012 -D sim ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s owner_tb -o "$BUILD/owner.vvp" \
        "$DIR/owner_tb.v" \
        "$RTL_DIR/north_bridge_v2.v" "$RTL_DIR/bus_ctrl_reg.v" \
        "$RTL_DIR/wide_ram.v" "$RTL_DIR/ram_win_adapter.v"; then
    echo "OWNER RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [2/2] 运行 =="
cd "$ROOT" || exit 1
TMPDIR="$BUILD" vvp "$BUILD/owner.vvp" 2>&1 | tee "$BUILD/owner.log"

if grep -q "^OWNER RESULT: PASS" "$BUILD/owner.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
