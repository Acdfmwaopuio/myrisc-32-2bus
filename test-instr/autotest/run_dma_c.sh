#!/usr/bin/env bash
#=============================================================================
# run_dma_c.sh -- 端到端（**C 版**）：用 C 写程序和 DMA 打交道，并跑通整条工具链
#
#   bash test-instr/autotest/run_dma_c.sh
#
# 它验的是两件事：
#   1. DMA 能被程序用起来（和 run_dma_e2e.sh 同一个 tb、同一套 20 项判据）；
#   2. **C 工具链**（cproc → qbe → 汇编器）在新内存图下能用。
#
# 与 run_dma_e2e.sh 的关系
# ------------------------
#   dma_e2e.asm  : 手写汇编，把 r15 设成 0xAA 当结束标志
#   dma_e2e.c    : C，设不了 r15，改往 0x0FFC 写一个 done magic
#   dma_e2e_tb.v : 两种结束标志任一都认 —— 所以**同一个 tb、同一套判据**
#                  同时覆盖两个版本，顺带证明两者语义一致。
#
# 工具链里踩过的三个坑（都在这里挡住）
# -----------------------------------
#   * `qbe` 的 myrisc32 后端把 crt0 的栈顶硬编码在
#     `qbe-1.2/myrisc32/emit.c`。新内存图下必须是 `lui sp, 0x4`（sp = 0x4000）。
#     **源码改了必须重编 qbe** —— 不重编的话栈落在 0x10000 的空洞里，
#     现象是"能跑但一用栈就错"。本脚本每次都 make 一遍 qbe。
#   * `emit.c` 的 Ocopy 从栈槽取值的分支原来会 `goto Table`，而 omap 表里
#     没有 load 条目 → `die("no match for load(w)")`。**任何局部变量溢出到
#     栈槽的 C 函数都编不过**。已修（直接发 lw）。
#   * 乘除单元在 `alu.v:62` 被 `ifdef USE_MULDIV` 整块裁掉（默认关）。所以
#     **C 代码里不要出现乘法**：数组下标 `a[i]`（int*）要乘 4，而本测试全用
#     指针自增绕开。要真用乘法就给仿真加 -D USE_MULDIV。
#
# 退出码：0 = DMA_E2E RESULT: PASS；1 = 编译/汇编/仿真失败
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

CC_DIR="$ROOT/tools/cproc-qbe-cc"
CPROC="$CC_DIR/cproc/cproc"
QBE="$CC_DIR/qbe-1.2/qbe"
# crt0（栈顶等内存图相关的东西）**由文件配置，不在编译器里硬编码**。
# 后端通过 MYRISC32_CRT0 读它，所以改内存图只要改这个 .s，不用重编 qbe。
CRT0="$CC_DIR/qbe-1.2/myrisc32/crt0.s"
AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
RTL_DIR="$ROOT/rtl-design"

# ---- 工具链会自动重编（都不进版本库，且改了源码必须重编）----
make -s -C "$CC_DIR/qbe-1.2" >/dev/null || {
  echo "!! qbe 构建失败，先跑 make -C tools/cproc-qbe-cc/qbe-1.2 看错误" >&2; exit 1; }
make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

# 与根 Makefile 的 rtl_srcs 保持一致（不含板级顶层/测试台）
RTL_FILES="instruction_decoder.v pcptr.v cpu_2bus_ver.v instr_reg.v regf.v \
           mcode_ctrl_v2.v soc_v2.v intr_ctrl.v north_bridge_v2.v gpio_reg.v \
           bus_ctrl_reg.v dma_ctrl.v \
           alu.v div32.v mul32.v wide_ram.v ram_win_adapter.v"

echo "== [1/4] cproc : dma_e2e.c -> .ssa =="
if ! "$CPROC" -emit-qbe "$DIR/dma_e2e.c" -o "$BUILD/dma_e2e_c.ssa"; then
    echo "DMA_E2E RESULT: FAIL (cproc error)"; exit 1
fi

echo "== [2/4] qbe : .ssa -> .asm（crt0 从 $CRT0 读）=="
if ! MYRISC32_CRT0="$CRT0" "$QBE" -o "$BUILD/dma_e2e_c.asm" "$BUILD/dma_e2e_c.ssa"; then
    echo "DMA_E2E RESULT: FAIL (qbe error)"; exit 1
fi

echo "== [3/4] 汇编 : .asm -> 字节级 hex -> 字级 hex =="
if ! "$AS" -i "$BUILD/dma_e2e_c.asm" -o "$BUILD/dma_e2e_c.hex" -f hex; then
    echo "DMA_E2E RESULT: FAIL (assemble error)"; exit 1
fi
python3 "$ROOT/tools/hex2words.py" "$BUILD/dma_e2e_c.hex" "$BUILD/dma_e2e_c_words.hex"

# 顺手做个静态检查：生成的代码里不该出现乘除法（默认构建里那单元被裁掉）
if grep -qE "^\s*(mul|mulu|div|divu|rem|remu)\s" "$BUILD/dma_e2e_c.asm"; then
    echo "  !! 警告：生成的汇编里有乘除法，而默认构建裁掉了乘除单元"
    grep -nE "^\s*(mul|mulu|div|divu|rem|remu)\s" "$BUILD/dma_e2e_c.asm" | head -3
fi

echo "== [4/4] 编译仿真并运行（同一个 tb，同一套判据）=="
srcs=()
for f in $RTL_FILES; do srcs+=("$RTL_DIR/$f"); done
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D sim -I "$RTL_DIR" \
        -s dma_e2e_tb -o "$BUILD/dma_e2e_c.vvp" \
        "$DIR/dma_e2e_tb.v" "${srcs[@]}"; then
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
