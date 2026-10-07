#!/usr/bin/env bash
#=============================================================================
# mkexe.sh -- 把一个 C 程序编成 bootloader 能搬的载荷（main.exe）
#
#   boot/mkexe.sh                       # 默认编 boot/main.c -> boot/build/main.exe
#   boot/mkexe.sh foo.c                 # 换源文件，产物还是 boot/build/main.exe
#   boot/mkexe.sh foo.c /tmp/bar.exe    # 换源文件也换产物路径
#
# main.exe 的约定（和 boot/bootloader.c 那边是一份契约，改这里必须同步
# boot/README.md 和 bootloader.c 的 BOOT_FILE/PAYLOAD_ADDR/PAYLOAD_MAX）
# -----------------------------------------------------------------------------
#   * **裸二进制**：文件第 0 个字节 = 加载地址上的第 0 个字节。
#   * 加载地址 = 0x4000，入口 = 0x4000（= 镜像第一个字节，那儿是 crt0 的 _start）。
#   * 长度 = **文件大小**。bootloader 不用去解析头部，FAT 目录项里就有。
#
# 为什么用 `ld --text-base 0x4000` 而不是在源码里写 `.org 0x4000`
# -----------------------------------------------------------------------------
#   `--text-base` 是链接期的事：段基址、符号地址、**重定位回填**全按 0x4000 算。
#   `.org` 只是挪段内游标 —— crt0 里 `lui ra, main` 那种绝对地址会算错。
#
#   ⚠ `ld` 默认会拦"入口不在 0"（硬件复位向量硬连线到 0，rtl-design/pcptr.v:35），
#     这是给上电镜像用的规矩。载荷本来就该在别处，所以显式加 `--payload` 放行。
#
# 为什么先 `as -c` 再 `ld`，而不是 `as` 一步到位
# -----------------------------------------------------------------------------
#   `as` 没有 `--text-base`（它内部链接时 base 全 0），只有独立的 `ld` 有。
#=============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="${1:-$ROOT/boot/main.c}"
OUT="${2:-$ROOT/boot/build/main.exe}"

CPROC="$ROOT/tools/cproc-qbe-cc/cproc/cproc"
QBE="$ROOT/tools/cproc-qbe-cc/qbe-1.2/qbe"
CRT0="$ROOT/tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s"
AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
LD="$ROOT/tools/assembler/bin/myrisc32-none-abi-ld"

# 载荷窗口：0x4000-0x7FFF（data1-4，16KB）。0x8000 以上是未译码空洞，
# 北桥对空洞是"静默成功"，越界不会当场报错，只会在运行期变成乱数据。
LOAD_ADDR=0x4000
LOAD_SIZE=0x4000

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

echo "== 4/4 ld    : .mo -> $OUT（--text-base $LOAD_ADDR --payload）=="
# ⚠ crt0 那个 .o 排第一：里面有 _start，而载荷的入口就在加载基址上。
"$LD" -o "$OUT" -f bin -e _start \
      --text-base "$LOAD_ADDR" --payload \
      "$BUILD/_crt0.mo" "$BUILD/_payload.mo"

SIZE=$(stat -c%s "$OUT")

# 越界必须**硬失败**：越界之后没有任何症状，只有运行期莫名其妙的错数据，
# 那种 bug 查起来比这里报一句贵得多。
if [ "$SIZE" -gt "$((LOAD_SIZE))" ]; then
    echo "!! 载荷 $SIZE 字节 > 窗口 $((LOAD_SIZE)) 字节 —— 尾部会落进 0x8000 以上的" >&2
    echo "   未译码空洞（北桥静默成功，不报错也不保存）。请精简程序。" >&2
    exit 1
fi

# 乘除法检查：默认比特流把乘除单元裁掉了（alu.v:62 的 ifdef USE_MULDIV），
# 生成物里出现它们就是运行期跑飞。
if grep -qE '^\s*(mul|mulu|div|divu|rem|remu)(i?u?)\s' "$BUILD/_payload.asm"; then
    echo "!! 生成的汇编里有乘除法，而默认比特流裁掉了乘除单元：" >&2
    grep -nE '^\s*(mul|mulu|div|divu|rem|remu)(i?u?)\s' "$BUILD/_payload.asm" | head -3 >&2
    echo "   （数组下标 a[i] 会引入乘法，改用指针自增或手写移位）" >&2
    exit 1
fi

echo
echo "载荷就绪：$OUT"
echo "  加载地址 = $LOAD_ADDR   入口 = $LOAD_ADDR   字节数 = $SIZE"
echo "  窗口剩余 = $((LOAD_SIZE - SIZE)) 字节"
echo
echo "想先不上 bootloader 验证它？  bash boot/smoke.sh"
