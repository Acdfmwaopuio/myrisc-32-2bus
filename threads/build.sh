#!/usr/bin/env bash
#=============================================================================
# threads/build.sh —— 把一个 C 程序 + 一个汇编侧 .s 编成上板镜像
#
#   bash threads/build.sh                            # 默认：blink2.c + kernel.s
#   NAME=repro ASM="threads/kernel.s threads/repro_probe.s" bash threads/build.sh
#                                                    # 换程序（C=threads/repro.c）
#   CFLAGS="-DTICK_CYCLES=200" bash threads/build.sh  # 仿真参数（压时间）
#   OUT=/tmp/x.hex bash threads/build.sh              # 换产物路径
#
# 产物：threads/build/<NAME>.hex（字节级 hex，可直接喂 dbg_host.py --prog）
#
# 上板：
#   python3 tops/dbg/dbg_host.py --prog threads/build/blink2.hex --secs 30
#   —— 走主机下载（HALT -> BURST_W -> RESET），**不需要重新综合**。
#
# 为什么这里要自己走 ld，而不是像 tops/dbg/prog/*.c 那样直接扔给 --prog
# ----------------------------------------------------------------------
#   dbg_host.py 的 compile_c() 只处理**单个 .c**（cproc -> qbe -> 汇编器，
#   没有 ld 这一步）。本程序是"C 一个 .o + 手写汇编一个 .o"，必须链接两个
#   目标文件，所以这里自己走完工具链、把 .hex 交给 --prog。
#   —— 这正是本仓库刚修好的那条路径：qbe 后端原来给函数标签不发 .globl，
#      跨 .mo 链接会报"未定义符号"。
#
# ⚠ 链接顺序：含 _start 的那个 .o 必须排第一。`_start` 已经标了 .globl，
#   那是解决**符号解析**的；**布局**仍由 ld 按命令行顺序排段决定，而复位
#   向量硬连线到 0。
#=============================================================================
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

# ---- 工具链自动重编：改了源码不重编，测的就是旧二进制 ----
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
