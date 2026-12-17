#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="${1:-$ROOT/boot/main.c}"
OUT="${2:-$ROOT/boot/build/main.exe}"

CPROC="$ROOT/tools/cproc-qbe-cc/cproc/cproc"
QBE="$ROOT/tools/cproc-qbe-cc/qbe-1.2/qbe"
CRT0="$ROOT/tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s"
AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
LD="$ROOT/tools/assembler/bin/myrisc32-none-abi-ld"

# 载荷窗口：0x4000-0xBFFF（data1-4，各 8K，共 32KB；2026-10-17 由 16KB 加深）。
# 0xC000 以上是未译码空洞，北桥对空洞是"静默成功"，越界不会当场报错，
# 只会在运行期变成乱数据。
LOAD_ADDR=0x4000
LOAD_SIZE=0x8000

BUILD="$ROOT/boot/build"
mkdir -p "$BUILD"

echo "== 1/4 cproc : $(basename "$SRC") -> .ssa =="
"$CPROC" -emit-qbe "$SRC" -o "$BUILD/_payload.ssa"

echo "== 2/4 qbe   : .ssa -> .asm =="
"$QBE" -o "$BUILD/_payload.asm" "$BUILD/_payload.ssa"

echo "== 3/4 as -c : crt0 + .asm -> .mo =="
# crt0（设栈顶 + 跳 main）是一份**普通汇编**，在这里当第一个输入汇编成目标文件。
"$AS" -c -i "$CRT0" -o "$BUILD/_crt0.mo" >/dev/null
"$AS" -c -i "$BUILD/_payload.asm" -o "$BUILD/_payload.mo" >/dev/null
# 调试控制台（P3.5）：dbg_putc 的原语。放成独立 .o，谁 include
#   devices/dbg-con/dbg_con.h 谁就用得上；不调用也只是多几十字节。
"$AS" -c -i "$ROOT/devices/dbg-con/dbg_con.s" -o "$BUILD/_dbgcon.mo" >/dev/null

echo "== 4/4 ld    : .mo -> $OUT（--text-base $LOAD_ADDR --payload）=="
# ⚠ crt0 那个 .o 排第一：里面有 _start，而载荷的入口就在加载基址上。
"$LD" -o "$OUT" -f bin -e _start \
      --text-base "$LOAD_ADDR" --payload \
      "$BUILD/_crt0.mo" "$BUILD/_payload.mo" "$BUILD/_dbgcon.mo"

SIZE=$(stat -c%s "$OUT")

# 越界必须**硬失败**：越界之后没有任何症状，只有运行期莫名其妙的错数据，
# 那种 bug 查起来比这里报一句贵得多。
if [ "$SIZE" -gt "$((LOAD_SIZE))" ]; then
    echo "!! 载荷 $SIZE 字节 > 窗口 $((LOAD_SIZE)) 字节 —— 尾部会落进 0xC000 以上的" >&2
    echo "   未译码空洞（北桥静默成功，不报错也不保存）。请精简程序。" >&2
    exit 1
fi

if grep -qE '^\s*(mul|mulu|div|divu|rem|remu)(i?u?)\s' "$BUILD/_payload.asm"; then
    N_MULDIV=$(grep -cE '^\s*(mul|mulu|div|divu|rem|remu)(i?u?)\s' "$BUILD/_payload.asm" || true)
    echo "提示：生成物含 $N_MULDIV 条乘除法 —— 板级镜像（tops/dbg 的 make full）带"
    echo "      USE_MULDIV，这是正常的；只有跑在不带该宏的镜像上才会出问题。"
fi

echo
echo "载荷就绪：$OUT"
echo "  加载地址 = $LOAD_ADDR   入口 = $LOAD_ADDR   字节数 = $SIZE"
echo "  窗口剩余 = $((LOAD_SIZE - SIZE)) 字节"
echo
echo "想先不上 bootloader 验证它？  bash boot/smoke.sh"
