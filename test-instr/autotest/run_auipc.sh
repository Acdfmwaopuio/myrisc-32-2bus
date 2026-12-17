#!/usr/bin/env bash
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
