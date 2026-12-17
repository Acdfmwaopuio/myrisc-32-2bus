#!/usr/bin/env bash
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

CC_DIR="$ROOT/tools/cproc-qbe-cc"
CPROC="$CC_DIR/cproc/cproc"
QBE="$CC_DIR/qbe-1.2/qbe"
# crt0（栈顶等内存图相关的东西）**是一份普通汇编**，不归编译器管。
# 它跟着程序一起交给汇编器，而且排第一个，所以改内存图只要改这个 .s。
CRT0="$CC_DIR/qbe-1.2/myrisc32/crt0.s"
AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
RTL_DIR="$ROOT/rtl-design"

# 工具链会自动重编（都不进版本库，且改了源码必须重编）
make -s -C "$CC_DIR/qbe-1.2" >/dev/null || {
  echo "!! qbe 构建失败，先跑 make -C tools/cproc-qbe-cc/qbe-1.2 看错误" >&2; exit 1; }
make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

echo "== [1/4] cproc : dma_e2e.c -> .ssa =="
if ! "$CPROC" -emit-qbe "$DIR/dma_e2e.c" -o "$BUILD/dma_e2e_c.ssa"; then
    echo "DMA_E2E RESULT: FAIL (cproc error)"; exit 1
fi

echo "== [2/4] qbe : .ssa -> .asm =="
if ! "$QBE" -o "$BUILD/dma_e2e_c.asm" "$BUILD/dma_e2e_c.ssa"; then
    echo "DMA_E2E RESULT: FAIL (qbe error)"; exit 1
fi

echo "== [3/4] 汇编 : crt0.s + .asm -> 字节级 hex -> 字级 hex =="
# crt0（设栈顶 + 跳 main）是一份**普通汇编**，当第一个输入传进去。
if ! "$AS" -i "$CRT0" -i "$BUILD/dma_e2e_c.asm" -o "$BUILD/dma_e2e_c.hex" -f hex; then
    echo "DMA_E2E RESULT: FAIL (assemble error)"; exit 1
fi
python3 "$ROOT/tools/hex2words.py" "$BUILD/dma_e2e_c.hex" "$BUILD/dma_e2e_c_words.hex"

# 顺手做个静态检查：生成的代码里不该出现乘除法（默认构建里那单元被裁掉）
if grep -qE "^\s*(mul|mulu|div|divu|rem|remu)\s" "$BUILD/dma_e2e_c.asm"; then
    echo "  !! 警告：生成的汇编里有乘除法，而默认构建裁掉了乘除单元"
    grep -nE "^\s*(mul|mulu|div|divu|rem|remu)\s" "$BUILD/dma_e2e_c.asm" | head -3
fi

echo "== [4/4] 编译仿真并运行（同一个 tb，同一套判据）=="
. "$DIR/rtl_srcs.sh"          # RTL 源文件清单（唯一一份，见该文件头）
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D sim ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s dma_e2e_tb -o "$BUILD/dma_e2e_c.vvp" \
        "$DIR/dma_e2e_tb.v" "${RTL_SRCS[@]}"; then
    echo "DMA_E2E RESULT: FAIL (compile error)"; exit 1
fi

cd "$ROOT" || exit 1
TMPDIR="$BUILD" vvp "$BUILD/dma_e2e_c.vvp" \
    "+hex=$BUILD/dma_e2e_c_words.hex" 2>&1 | tee "$BUILD/dma_e2e_c.log"

if grep -q "^DMA_E2E RESULT: PASS" "$BUILD/dma_e2e_c.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
