#!/usr/bin/env bash
#=============================================================================
# smoke.sh -- 不上 bootloader，直接把载荷跑到 0x4000 上验证
#
#   bash boot/smoke.sh                     # 用 boot/build/main.exe
#   bash boot/smoke.sh /tmp/foo.exe        # 换一个载荷
#
# 干什么
# ------
#   编一个"两步走"的镜像：
#       .org 0x0000   跳板：lui r1, 0x4 / jalr zero, r1, 0   —— 硬件复位向量在 0，
#                     这两条把 PC 送到 0x4000
#       .org 0x4000   载荷原样铺开（main.exe 的字节）
#   然后交给 tops/dbg/dbg_host.py 下载。对 CPU 来说这和"bootloader 已经搬完、
#   跳过去了"完全等价 —— 差别只是这次的搬运工是下载器，不是你的 bootloader。
#
# 为什么需要它
# ------------
#   载荷自己没法单独跑：硬件复位向量硬连线到 0（rtl-design/pcptr.v:35），
#   而下载器只能写 RAM、不能设 PC。所以在 bootloader 写出来之前，这是唯一能
#   验证"链到 0x4000 的载荷真的能跑"的办法。bootloader 出来后它就是对照组：
#   两边现象不一样，问题一定在搬运/入口，不在载荷本身。
#
# 产物
# ----
#   boot/build/smoke.hex    逐字节的 $readmemh（0x0 跳板 + 0x4000 载荷，中间是空洞）
#
# ⚠ hex 是稀疏的（中间 0x4000 那段不写），但下载器按地址范围传，所以
#   0x0000-0x7FFF 这 32KB RAM 会被完整覆盖一遍 —— 这是有意的：
#   空的地方填 0，载荷拿到的初始内存和 bootloader 场景一致。
#=============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXE="${1:-$ROOT/boot/build/main.exe}"
LOAD_ADDR=0x4000

AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
BUILD="$ROOT/boot/build"
SMOKE_S="$BUILD/_smoke.s"
SMOKE_HEX="$BUILD/smoke.hex"

if [ ! -f "$EXE" ]; then
    echo "!! 找不到载荷 $EXE —— 先跑 bash boot/mkexe.sh" >&2
    exit 1
fi

mkdir -p "$BUILD"

# 跳板 + 载荷。
#
# 跳板用 lui+jalr 而不是 `jal @0x4000`：后者是 PC 相对的，得靠汇编器算，
# 而这里要的就是一个**绝对**的 0x4000（lui 的语义是 uimm20 << 12，
# 所以 0x4000 要写成 0x4）。
{
    echo "// 自动生成，别改 —— 见 boot/smoke.sh"
    echo ".org 0x0"
    echo "    lui  r1, 0x4"
    echo "    jalr zero, r1, 0"
    echo ".org $LOAD_ADDR"
    # od 出来是**十进制**，所以 .byte 也写十进制 —— 别在数字前面套 0x，
    # 那会把 66 当十六进制读成 102（第一版就是这么错的，载荷第一字节
    # lui sp,0x4 的 0x42=66 变成了 0x66）。
    od -An -v -tu1 "$EXE" | tr -s ' ' '\n' | grep -v '^$' | sed 's/^/.byte /'
} > "$SMOKE_S"

"$AS" -i "$SMOKE_S" -o "$SMOKE_HEX" -f hex >/dev/null

SIZE=$(stat -c%s "$EXE")
echo "跳板镜像就绪：$SMOKE_HEX"
echo "  0x0000  跳板（lui r1, 0x4 / jalr zero, r1, 0）"
echo "  $LOAD_ADDR  载荷 $SIZE 字节（来自 $EXE）"
echo
echo "两种跑法："
echo
echo "  a) 只下载，用眼睛看 LED 流水（下载器 2 秒就回来，不用 --secs 干等）："
echo "       python3 tops/dbg/dbg_host.py --port /dev/ttyUSB2 \\"
echo "           --prog boot/build/smoke.hex --no-run --no-verify"
echo
echo "  b) 带自动判定（推荐）：跑完用数据证明载荷执行到了 0x4000，退出后 LED 接着流水"
echo "       python3 boot/smoke_check.py"
