#!/usr/bin/env bash
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
BUILD="${BUILD:-$DIR/build}"
NAME="${NAME:-blink2}"		# 产物名（也当默认的 C 源名）
SRC="${SRC:-$DIR/$NAME.c}"	# C 侧：main + 线程体
ASM="${ASM:-$DIR/kernel.s}"	# 汇编侧：调度器（可给多个，空格分隔；换程序一般不用换它）
OUT="${OUT:-$BUILD/$NAME.hex}"
CFLAGS="${CFLAGS:-}"
mkdir -p "$BUILD"

CC="$ROOT/tools/cproc-qbe-cc"
CPROC="$CC/cproc/cproc"
QBE="$CC/qbe-1.2/qbe"
CRT0="$CC/qbe-1.2/myrisc32/crt0.s"
AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
LD="$ROOT/tools/assembler/bin/myrisc32-none-abi-ld"

# 工具链自动重编：改了源码不重编，测的就是旧二进制
make -s -C "$CC/qbe-1.2" >/dev/null || {
  echo "!! qbe 构建失败，先跑 make -C tools/cproc-qbe-cc/qbe-1.2 看错误" >&2; exit 1; }
make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

echo "== [1/5] cproc : $NAME.c -> .ssa  ${CFLAGS:+（CFLAGS=$CFLAGS）}"
# -I "$DIR"                -> #include "mmio.h"
# -I "$ROOT/devices/std-uart" -> #include "uart.h"（用户串口，pin73/74）
"$CPROC" -emit-qbe -I "$DIR" -I "$ROOT/devices/std-uart" $CFLAGS \
         "$SRC" -o "$BUILD/$NAME.ssa" || exit 1

echo "== [2/5] qbe   : .ssa -> .asm"
"$QBE" -o "$BUILD/$NAME.asm" "$BUILD/$NAME.ssa" || exit 1

# 前哨：跨 .mo 链接靠的就是 .globl，发不出来后面必红（报错很难指根因）。
#   ⚠ `_start` 不在 $NAME.asm 里了 —— crt0 现在是**普通汇编输入**（$CRT0），
#     由下面第 [4/5] 步单独汇编成 crt0.mo，排在自己前面。
for sym in sched_switch; do
  if ! grep -qE "^[[:space:]]*\.globl[[:space:]]+$sym[[:space:]]*$" "$BUILD/$NAME.asm"; then
    echo "!! $NAME.asm 里没有 '.globl $sym'" >&2
    echo "   -> myrisc32/emit.c 的 myrisc32_emitfn() 那段 .globl 发丢了？" >&2
    exit 1
  fi
done
if ! grep -qE "^[[:space:]]*\.globl[[:space:]]+_start[[:space:]]*$" "$CRT0"; then
  echo "!! $CRT0 里没有 '.globl _start'（入口符号必须是 global）" >&2
  exit 1
fi

echo "== [3/5] as -c : C 侧 .asm -> $NAME.mo"
"$AS" -c -i "$BUILD/$NAME.asm" -o "$BUILD/$NAME.mo" || exit 1

echo "== [4/5] as -c : crt0 + 汇编侧"
#   crt0 那个 .o **必须排第一**：里面有 _start，而复位向量硬连线到 0，
#   段基址按命令行顺序分配。
"$AS" -c -i "$CRT0" -o "$BUILD/crt0.mo" || exit 1
OBJS=("$BUILD/crt0.mo" "$BUILD/$NAME.mo")
for s in $ASM; do
  o="$BUILD/$(basename "${s%.s}").mo"
  "$AS" -c -i "$s" -o "$o" || exit 1
  OBJS+=("$o")
done

echo "== [5/5] ld    : ${#OBJS[@]} 个 .mo 一起链 -> $OUT"
if ! "$LD" -o "$OUT" -f hex --map "${OBJS[@]}" \
        2>&1 | tee "$BUILD/${NAME}_ld.log"; then
  exit 1
fi
if grep -q "未定义符号" "$BUILD/${NAME}_ld.log"; then
  echo "!! 链接期有未定义符号（见上）" >&2; exit 1
fi

# 段布局搬出来看一眼：代码/数据**必须**远低于 TASK0_STACK_TOP(0x3000)，
# 否则线程栈会直接盖在代码上 —— 那种错在板上表现为"跑到一半乱跳"。
echo ""
echo "⚠ 检查：.text/.rodata/.data 的末尾必须远低于 0x3000（TASK0_STACK_TOP）"
sed -n '/段布局/,/^$/p' "$BUILD/${NAME}_ld.log"
