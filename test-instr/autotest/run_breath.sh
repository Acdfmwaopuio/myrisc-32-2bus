#!/usr/bin/env bash
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

CC_DIR="$ROOT/tools/cproc-qbe-cc"
CPROC="$CC_DIR/cproc/cproc"
QBE="$CC_DIR/qbe-1.2/qbe"
CRT0="$CC_DIR/qbe-1.2/myrisc32/crt0.s"
AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
RTL_DIR="$ROOT/rtl-design"

# 程序源码：**与上板用的是同一份**（tops/dbg/prog/breath_dma.c），
# 这里只是多传一个 -D 把一级亮度缩短。
SRC="$ROOT/tops/dbg/prog/breath_dma.c"
SIM_HOLD="${SIM_HOLD:-4}"
SIM_SLOTS="${SIM_SLOTS:-64}"          # 一个 PWM 周期的槽数（默认 256）
SIM_DUTY_STEP="${SIM_DUTY_STEP:-4}"   # 每级亮度的槽数步进（默认 4）

make -s -C "$CC_DIR/qbe-1.2" >/dev/null || {
  echo "!! qbe 构建失败，先跑 make -C tools/cproc-qbe-cc/qbe-1.2 看错误" >&2; exit 1; }
make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

echo "== [1/4] cproc : breath_dma.c -> .ssa（-DSLOTS=$SIM_SLOTS -DDUTY_STEP=$SIM_DUTY_STEP -DHOLD=$SIM_HOLD）=="
if ! "$CPROC" -emit-qbe -DSLOTS="$SIM_SLOTS" -DDUTY_STEP="$SIM_DUTY_STEP" \
        -DHOLD="$SIM_HOLD" "$SRC" -o "$BUILD/breath.ssa"; then
    echo "BREATH RESULT: FAIL (cproc error)"; exit 1
fi

echo "== [2/4] qbe : .ssa -> .asm =="
if ! "$QBE" -o "$BUILD/breath.asm" "$BUILD/breath.ssa"; then
    echo "BREATH RESULT: FAIL (qbe error)"; exit 1
fi

echo "== [3/4] 汇编 : crt0.s + .asm -> 字节级 hex -> 字级 hex =="
# crt0（设栈顶 + 跳 main）是一份**普通汇编**，当第一个输入传进去。
if ! "$AS" -i "$CRT0" -i "$BUILD/breath.asm" -o "$BUILD/breath.hex" -f hex; then
    echo "BREATH RESULT: FAIL (assemble error)"; exit 1
fi
python3 "$ROOT/tools/hex2words.py" "$BUILD/breath.hex" "$BUILD/breath_words.hex"

# 默认构建里乘除单元被裁掉（alu.v:62 的 USE_MULDIV）。本程序全靠指针/下标
# 步长 1 绕开乘法，所以这里应该一条乘除都没有。
if grep -qE "^[[:space:]]*(mul|mulu|div|divu|rem|remu)[[:space:]]" "$BUILD/breath.asm"; then
    echo "  !! 失败：生成的汇编里有乘除法，而默认构建裁掉了乘除单元"
    grep -nE "^[[:space:]]*(mul|mulu|div|divu|rem|remu)[[:space:]]" "$BUILD/breath.asm" | head -3
    echo "BREATH RESULT: FAIL (uses muldiv)"; exit 1
fi

echo "== [4/4] 编译仿真并运行 =="
. "$DIR/rtl_srcs.sh"          # RTL 源文件清单（唯一一份，见该文件头）
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D sim -I "$RTL_DIR" \
        -DTB_SLOTS="$SIM_SLOTS" -DTB_DUTY_STEP="$SIM_DUTY_STEP" -DTB_HOLD="$SIM_HOLD" \
        -s breath_tb -o "$BUILD/breath.vvp" \
        "$DIR/breath_tb.v" "${RTL_SRCS[@]}"; then
    echo "BREATH RESULT: FAIL (compile error)"; exit 1
fi

cd "$ROOT" || exit 1
TMPDIR="$BUILD" vvp "$BUILD/breath.vvp" \
    "+hex=$BUILD/breath_words.hex" 2>&1 | tee "$BUILD/breath.log"

if grep -q "^BREATH RESULT: PASS" "$BUILD/breath.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
