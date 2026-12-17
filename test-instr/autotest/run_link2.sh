#!/usr/bin/env bash
#           if (symtab_find(&objs[self]->syms, name, addr)) return true;   // 自己：全部
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

CC_DIR="$ROOT/tools/cproc-qbe-cc"
CPROC="$CC_DIR/cproc/cproc"
QBE="$CC_DIR/qbe-1.2/qbe"
# crt0（栈顶等内存图相关的东西）由文件配置，不在编译器里硬编码
CRT0="$CC_DIR/qbe-1.2/myrisc32/crt0.s"
AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
LD="$ROOT/tools/assembler/bin/myrisc32-none-abi-ld"
RTL_DIR="$ROOT/rtl-design"

C_SRC="$DIR/link2_c.c"
ASM_SRC="$DIR/link2_asm.s"

# 工具链自动重编：qbe 改了源码不重编，测的就是旧二进制
make -s -C "$CC_DIR/qbe-1.2" >/dev/null || {
  echo "!! qbe 构建失败，先跑 make -C tools/cproc-qbe-cc/qbe-1.2 看错误" >&2; exit 1; }
make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

echo "== [1/6] cproc : link2_c.c -> .ssa =="
"$CPROC" -emit-qbe "$C_SRC" -o "$BUILD/link2_c.ssa" || {
  echo "LINK2 RESULT: FAIL (cproc error)"; exit 1; }

echo "== [2/6] qbe   : .ssa -> .asm =="
"$QBE" -o "$BUILD/link2_c.asm" "$BUILD/link2_c.ssa" || {
  echo "LINK2 RESULT: FAIL (qbe error)"; exit 1; }

# 顺手验一下修复真的生效了：非 static 的 c_callback 必须带 .globl。
# 这是本测试的"前哨"—— 后面 ld 报的"未定义符号"很难指到根因，这一句能。
if ! grep -qE "^[[:space:]]*\.globl[[:space:]]+c_callback[[:space:]]*$" "$BUILD/link2_c.asm"; then
  echo "!! link2_c.asm 里没有 '.globl c_callback'" >&2
  echo "   -> myrisc32/emit.c 的 myrisc32_emitfn() 里那段 .globl 发丢了？" >&2
  echo "      跨 .mo 链接会因此报'未定义符号'。" >&2
  echo "LINK2 RESULT: FAIL (.globl 未发射)"; exit 1
fi
#   ⚠ `_start` 已经不在这里了 —— crt0 是**普通汇编输入**（$CRT0），
#     由下面第 [3/6] 步单独汇编成 crt0.mo，链接时排第一。
if ! grep -qE "^[[:space:]]*\.globl[[:space:]]+_start[[:space:]]*$" "$CRT0"; then
  echo "!! $CRT0 里没有 '.globl _start'（入口符号应是 global）" >&2
  echo "LINK2 RESULT: FAIL (.globl _start 未发射)"; exit 1
fi

echo "== [3/6] as -c : crt0.s + C 侧 .asm -> .mo =="
"$AS" -c -i "$CRT0" -o "$BUILD/link2_crt0.mo" || {
  echo "LINK2 RESULT: FAIL (assemble crt0 error)"; exit 1; }
"$AS" -c -i "$BUILD/link2_c.asm" -o "$BUILD/link2_c.mo" || {
  echo "LINK2 RESULT: FAIL (assemble C error)"; exit 1; }

echo "== [4/6] as -c : 汇编侧 link2_asm.s -> link2_asm.mo（**单独汇编**）=="
"$AS" -c -i "$ASM_SRC" -o "$BUILD/link2_asm.mo" || {
  echo "LINK2 RESULT: FAIL (assemble asm error)"; exit 1; }

echo "== [5/6] ld    : **三个 .mo 一起链** -> .hex =="
#   顺序：含 _start 的那个（crt0）在最前，然后 C 侧，最后汇编侧。
#   不是因为 -e（链接期查符号与顺序无关），而是因为 assign_bases 按命令行
#   顺序排段 —— 复位向量硬连线到 0。
if ! "$LD" -o "$BUILD/link2.hex" -f hex --map \
        "$BUILD/link2_crt0.mo" "$BUILD/link2_c.mo" "$BUILD/link2_asm.mo" 2>&1 | tee "$BUILD/link2_ld.log"; then
  echo "LINK2 RESULT: FAIL (link error)"; exit 1
fi
if grep -q "未定义符号" "$BUILD/link2_ld.log"; then
  echo "LINK2 RESULT: FAIL (链接期有未定义符号，见上)" >&2; exit 1
fi

python3 "$ROOT/tools/hex2words.py" "$BUILD/link2.hex" "$BUILD/link2.words.hex" || {
  echo "LINK2 RESULT: FAIL (hex2words)"; exit 1; }

echo "== [6/6] 编译仿真并运行 =="
. "$DIR/rtl_srcs.sh"          # RTL 源文件清单（唯一一份，见该文件头）
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D USE_MULDIV ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s link2_tb -o "$BUILD/link2.vvp" \
        "$DIR/link2_tb.v" "${RTL_SRCS[@]}"; then
  echo "LINK2 RESULT: FAIL (compile error)"; exit 1
fi

cd "$ROOT" || exit 1
TMPDIR="$BUILD" vvp "$BUILD/link2.vvp" \
    "+hex=$BUILD/link2.words.hex" 2>&1 | tee "$BUILD/link2.log"

echo ""
if grep -q "^LINK2 RESULT: PASS" "$BUILD/link2.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
