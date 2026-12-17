#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="${1:-$ROOT/boot/bootloader.c}"
OUT="${2:-$ROOT/boot/build/bootloader.hex}"

CPROC="$ROOT/tools/cproc-qbe-cc/cproc/cproc"
QBE="$ROOT/tools/cproc-qbe-cc/qbe-1.2/qbe"
CRT0="$ROOT/tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s"
AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"

# block0 是 16KB（0x0000-0x3FFF），镜像从 0 开始铺，**栈从 0x4000 往下长**。
# 所以"镜像大小 + 栈"必须 <= 16KB。留 2KB 给栈：这东西的调用链不深
# （main -> fat32_read -> 软 SPI），但 buf[512] 那种局部变量是实打实的。
BLOCK0=0x4000
STACK_RESERVE=0x800

BUILD="$ROOT/boot/build"
mkdir -p "$BUILD"

echo "== 1/3 cproc : $(basename "$SRC") -> .ssa =="
"$CPROC" ${MKBOOT_DEFS:-} -emit-qbe "$SRC" -o "$BUILD/_boot.ssa"

echo "== 2/3 qbe   : .ssa -> .asm =="
"$QBE" -o "$BUILD/_boot.asm" "$BUILD/_boot.ssa"

echo "== 3/3 as    : crt0.s + .asm -> $OUT（栈顶=0x4000）=="
"$AS" -i "$CRT0" -i "$BUILD/_boot.asm" -i "$ROOT/devices/dbg-con/dbg_con.s" \
      -o "$OUT" -f hex | tail -3

# 大小：hex 是"一字节一行"，所以数一下纯字节行
SIZE=$(grep -cE '^[0-9A-Fa-f]{2}$' "$OUT")
MAX=$((BLOCK0 - STACK_RESERVE))

echo
printf "镜像 %d 字节（上限 %d = 16KB - 2KB 栈）\n" "$SIZE" "$MAX"
printf "  栈余量 %d 字节\n" "$((BLOCK0 - SIZE))"
if [ "$SIZE" -gt "$MAX" ]; then
    cat >&2 <<EOF
!! bootloader 镜像 $SIZE 字节，超过 $MAX 字节的上限。
   它在 block0（16KB）里从 0 开始铺，栈从 0x4000 往下长 —— 镜像一大，
   栈就没地方了，而栈溢出不会报错，只会悄悄改掉代码，症状是"跑着跑着乱跳"。
   要减体积：先把 uart_* 的诊断字符串砍掉（它们是 .data 里最占地方的一块）。
EOF
    exit 1
fi

echo
echo "下载并跑（开发期）："
echo "  python3 tops/dbg/dbg_host.py --port /dev/ttyUSB2 \\"
echo "      --prog boot/build/bootloader.hex --no-run --no-verify"
echo "用户串口 /dev/ttyUSB0 @115200 能看到它每一步的进度。"
