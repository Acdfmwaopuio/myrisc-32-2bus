#!/usr/bin/env bash
#=============================================================================
# run_auipc.sh -- 【auipc 取的是本条指令的地址】一键入口
#
#   bash test-instr/autotest/run_auipc.sh
#
# 与 run_iret_branch.sh 同一套流程，换成 auipc.asm + auipc_tb.v：
#   1. 汇编 auipc.asm
#   2. iverilog 编译 auipc_tb.v + rtl-design/*.v（-D test -D USE_MULDIV）
#   3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
#
# 这条测试盯的是 09-auipc 微码里的 `abus_sel_past_pc`（bus 13 = 本条指令地址）。
# 写成 `abus_sel_pc`（bus 4 = 下一条取指地址）照样能编译、大部分程序也看不出，
# 但每条 auipc 都偏 4 字节。三个见证字里有**两个**能抓到它：
#   mem[0x100] == 0x40（写成 bus 4 得 0x44）
#   mem[0x108] == 0xFFFFF048（写成 bus 4 得 0xFFFFF04C）
#
# 另外两项覆盖汇编器/链接器的 **PC 相对配对**（`auipc rd, @sym` + `addi rd, rd, @sym`）：
#   mem[0x10C] == 0x800（@target，正位移，跨 4KB 页）
#   mem[0x110] == 0x58 （@symref，往回指，负位移）
# 那一对的三条硬校验（必须相邻 / 必须挂在 auipc 上 / 符号与 addend 一致）在
# tools/assembler/test/test_runner.sh 的 test_auipc 里，这里不重复跑。
#
# 退出码：0 = 5 项检查全过；1 = 有失败/超时/编译错误
# 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
#   build/auipc.vcd   波形（含 pc_pointing / past_pc / mc_mpc / alu_res）
#   build/auipc.log   运行日志
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"

# 汇编器的 bin/ 不进版本库，而且源码改动会改变它接受的语言。这里无条件 make
# 一次 —— 已是最新时几乎零开销；少了它就会出现"改了 instruct_def.c 却拿旧
# 二进制去汇编 auipc"，失败信息完全指不到真正的原因。
make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

RTL_DIR="$ROOT/rtl-design"

echo "== [1/3] 汇编 auipc.asm =="
if ! "$AS" -i "$DIR/auipc.asm" -o "$BUILD/auipc.hex" -f hex; then
    echo "AUIPC RESULT: FAIL (assemble error)"
    exit 1
fi

echo "== [2/3] 编译仿真 =="
. "$DIR/rtl_srcs.sh"          # RTL 源文件清单（唯一一份，见该文件头）
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D USE_MULDIV ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s auipc_tb -o "$BUILD/auipc.vvp" \
        "$DIR/auipc_tb.v" "${RTL_SRCS[@]}"; then
    echo "AUIPC RESULT: FAIL (compile error)"
    exit 1
fi

echo "== [3/3] 运行（波形 -> $BUILD/auipc.vcd）=="
cd "$ROOT" || exit 1
# 宽 RAM 是字数组，$readmemh 要字级 hex：先把汇编器的字节级 hex 转一遍
python3 "$ROOT/tools/hex2words.py" "$BUILD/auipc.hex" "$BUILD/auipc_words.hex"
TMPDIR="$BUILD" vvp "$BUILD/auipc.vvp" \
    "+hex=$BUILD/auipc_words.hex" "+vcd=$BUILD/auipc.vcd" 2>&1 \
    | tee "$BUILD/auipc.log"

if grep -q "^AUIPC RESULT: PASS" "$BUILD/auipc.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
