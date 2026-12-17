#!/usr/bin/env bash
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
