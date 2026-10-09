#!/usr/bin/env bash
#=============================================================================
# run_owner.sh -- 北桥「所有权 + 违规通道」的组件级回归入口
#
#   bash test-instr/autotest/run_owner.sh
#
# 编译并运行 owner_tb：
#   * 被测：rtl-design/north_bridge_v2.v（2 主机口 + 11 设备端口 + owner mux）
#           rtl-design/bus_ctrl_reg.v （OWN / PERR）
#   * 真实设备：wide_ram + ram_win_adapter（d0 block0 / d1 data1，
#               有真实访问延迟 —— 锁存用例要靠它制造"事务在飞"的窗口）
#   * 其余设备端口用 tb 内的 dev_stub 顶替（记录"有没有被碰过"）
#   * **不需要 CPU / 微码 / 汇编器 / soc_v2**：tb 直接以两个总线主机的身份
#     驱动 h0 / h1，所以能精确指定"谁在什么时候访问哪个设备"
#
# -D sim 是给 wide_ram 的：它在 initial 里清零，否则没写过的字读到 x。
#
# 退出码：0 = OWNER RESULT: PASS；1 = 编译错误/有失败/超时
#=============================================================================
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
