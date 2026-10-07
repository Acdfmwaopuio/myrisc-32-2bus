#!/usr/bin/env bash
#=============================================================================
# run_pic.sh -- 【C 工具链生成的是位置无关代码（PIC）】一键入口
#
#   bash test-instr/autotest/run_pic.sh
#
# 不需要仿真、不需要板子 —— 这是**工具链属性**的测试，纯编译/链接：
#
#   1. cproc + qbe 把 pic_probe.c 编成汇编
#   2. 汇编里**不许有** `lui rd, <符号>`（绝对取址）
#      必须有 `auipc rd, @符号`（PC 相对取址）
#   3. 同一份 .mo 用 --text-base 0x4000 和 0x6000 各链一次
#   4. 两个镜像**逐字节相同**  <- 这就是 PIC 的定义
#
# 为什么判据是"两个基址的镜像逐字节相同"而不是"跑通了"：
#   跑通只能说明在**链接的那个基址**上算对了；绝对取址的代码换个加载地址
#   照样能编译、能链接，只是运行期悄悄指到老地方（而北桥对未译码地址是
#   "静默成功"，所以症状往往不是崩，是数据不对）。逐字节比对是**直接**
#   验证"与基址无关"，不需要真去换个地址跑。
#
# 背景：`loadaddr()` 原来发的是 `lui rd, sym` + `addi rd, rd, sym`（绝对），
#   2026-10-06 改成 `auipc rd, @sym` + `addi rd, rd, @sym`。crt0 跳 main
#   也从 lui+addi+jalr 改成一条 PC 相对的 `jal zero, zero, @main`。
#
# 退出码：0 = 4 项检查全过；1 = 有失败
# 产物都在 test-instr/autotest/build/
#   build/pic.asm / pic_0x4000.bin / pic_0x6000.bin
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

CPROC="$ROOT/tools/cproc-qbe-cc/cproc/cproc"
QBE="$ROOT/tools/cproc-qbe-cc/qbe-1.2/qbe"
CRT0="$ROOT/tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s"
AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
LD="$ROOT/tools/assembler/bin/myrisc32-none-abi-ld"

N=4
npass=0
nfail=0
chk() {
    if [ "$2" = "1" ]; then
        npass=$((npass + 1)); printf '  PASS  %-14s %s\n' "$1" "$3"
    else
        nfail=$((nfail + 1)); printf '  FAIL  %-14s %s\n' "$1" "$3"
    fi
}

# 工具链的 bin/ 不进版本库；这里无条件 make 一次（已是最新时几乎零开销）。
# ⚠ qbe **必须**重编 —— 后端源码改了而二进制没重编，测的还是旧行为。
make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败" >&2; exit 1; }
make -s -C "$ROOT/tools/cproc-qbe-cc/qbe-1.2" >/dev/null 2>&1 || {
  echo "!! qbe 构建失败，先跑 make -C tools/cproc-qbe-cc/qbe-1.2 看错误" >&2; exit 1; }

echo "== [1/4] cproc + qbe : pic_probe.c -> .asm =="
if ! "$CPROC" -emit-qbe "$DIR/pic_probe.c" -o "$BUILD/pic.ssa" 2>/dev/null; then
    echo "PIC RESULT: FAIL (cproc 失败)"; exit 1
fi
if ! "$QBE" -o "$BUILD/pic.asm" "$BUILD/pic.ssa" 2>/dev/null; then
    echo "PIC RESULT: FAIL (qbe 失败)"; exit 1
fi

echo "== [2/4] 检查有没有绝对符号取址 =="
# `lui rd, <符号>`（操作数是名字而不是数字）= 绝对取址，PIC 里不许有。
# 常量那种 `lui rd, 3` 是合法的（那是 li 的大立即数展开），所以按"是不是
# 数字"区分，而不是一棍子打死 lui。
ABS=$(grep -nE '^[[:space:]]*lui[[:space:]]+[a-z0-9]+,[[:space:]]*[A-Za-z_.]' \
        "$BUILD/pic.asm" | grep -v '@' || true)
HAS_AUIPC=$(grep -cE '^[[:space:]]*auipc[[:space:]]+' "$BUILD/pic.asm" || true)
NEG_ABS=1; [ -n "$ABS" ] && NEG_ABS=0
HAS_HI=0; [ "$HAS_AUIPC" -gt 0 ] && HAS_HI=1

chk "no-abs-symbol" "$NEG_ABS" \
    "$([ "$NEG_ABS" = 1 ] && echo 'no lui rd,<symbol>: every symbol address is PC-relative' \
                          || echo "found absolute symbol addressing: $(echo "$ABS" | head -1)")"
chk "has-auipc" "$HAS_HI" \
    "$([ "$HAS_HI" = 1 ] && echo "found $HAS_AUIPC auipc: globals go through auipc+addi" \
                          || echo 'no auipc at all: program may not touch any global')"

echo "== [3/4] 汇编 =="
if ! "$AS" -c -i "$BUILD/pic.asm" -o "$BUILD/pic.mo" >/dev/null 2>&1; then
    echo "PIC RESULT: FAIL (汇编失败)"; exit 1
fi
# crt0（_start 在那儿）也是一份普通汇编，单独汇编成 .mo，链接时排第一。
if ! "$AS" -c -i "$CRT0" -o "$BUILD/pic_crt0.mo" >/dev/null 2>&1; then
    echo "PIC RESULT: FAIL (crt0 汇编失败)"; exit 1
fi

echo "== [4/4] 两个基址各链一次，逐字节比对 =="
ok_link=1
for BASE in 0x4000 0x6000; do
    if ! "$LD" -o "$BUILD/pic_$BASE.bin" -f bin -e _start \
               --text-base "$BASE" --payload \
               "$BUILD/pic_crt0.mo" "$BUILD/pic.mo" >/dev/null 2>&1; then
        ok_link=0
    fi
done
chk "link-2-bases" "$ok_link" \
    "$([ "$ok_link" = 1 ] && echo 'same .mo linked at 0x4000 and 0x6000' \
                          || echo 'link failed at one of the bases')"

SAME=0
if [ "$ok_link" = 1 ] && cmp -s "$BUILD/pic_0x4000.bin" "$BUILD/pic_0x6000.bin"; then
    SAME=1
fi
chk "byte-identical" "$SAME" \
    "$([ "$SAME" = 1 ] && echo 'the two images are byte-identical: the payload is position-independent' \
                       || echo 'images differ: something still bakes in the link address')"

echo "PIC SUMMARY: $npass/$N PASS, $nfail FAIL"
if [ "$nfail" -eq 0 ]; then
    echo "PIC RESULT: PASS"
    exit 0
fi
echo "PIC RESULT: FAIL ($nfail/$N)"
exit 1
