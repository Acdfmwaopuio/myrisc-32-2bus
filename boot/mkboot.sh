#!/usr/bin/env bash
#=============================================================================
# mkboot.sh -- 把 boot/bootloader.c 编成能下载/能烧进 ROM 的镜像
#
#   bash boot/mkboot.sh                 # -> boot/build/bootloader.hex
#   bash boot/mkboot.sh foo.c out.hex   # 换源文件 / 换产物
#
# 产物是**逐字节的 $readmemh hex**，给两个用途：
#   1. 开发期：`python3 tops/dbg/dbg_host.py --prog boot/build/bootloader.hex`
#      或者直接 `--prog boot/bootloader.c`（dbg_host 自己会走这条工具链）；
#   2. 出厂：把这份 hex 换成 `data/ram_init.hex` 再重出比特流，就变成上电
#      直接跑的 bootloader —— 那一步要人来做（涉及综合，见 AGENTS.md §1）。
#
# 为什么不是 `-f bin`：0x0000 起步的镜像要烧进 ROM/下载器，而两者的入口都是
# top/dbg 的 `$readmemh`。载荷（main.exe）反过来要裸二进制，那是 mkexe.sh 的事。
#=============================================================================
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
# MKBOOT_DEFS 用来加编译期开关，眼下主要一条是 `-D UART_NO_TX` ——
# 板上比特流没带 `-D USE_USART` 时 uart_dev 整块不在设计里，uart_putc 会死在
# "等 tx_ready"（STAT 恒 0）上，这时得编一份哑串口的镜像。
# 见 devices/std-uart/uart.h 顶部与 boot/README.md。
# shellcheck disable=SC2086
"$CPROC" ${MKBOOT_DEFS:-} -emit-qbe "$SRC" -o "$BUILD/_boot.ssa"

echo "== 2/3 qbe   : .ssa -> .asm =="
"$QBE" -o "$BUILD/_boot.asm" "$BUILD/_boot.ssa"

echo "== 3/3 as    : crt0.s + .asm -> $OUT（栈顶=0x4000）=="
# crt0（设栈顶 + 跳 main）是一份**普通汇编**，当第一个输入传进去。
# ⚠ 排第一：复位向量硬连线到 0，段基址按命令行顺序分配。
# dbg_con.s 排最后：它只提供调试控制台（P3.5）的 dbg_putc；谁 include
#   devices/dbg-con/dbg_con.h 谁就用得上，不调用也只是多几十字节。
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
