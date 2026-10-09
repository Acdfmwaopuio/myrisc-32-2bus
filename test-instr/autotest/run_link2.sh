#!/usr/bin/env bash
#=============================================================================
# run_link2.sh -- 【跨目标文件链接】：C 和手写汇编分别汇编成两个 .mo，链在一起跑
#
#   bash test-instr/autotest/run_link2.sh
#
# 它验的是工具链里一条**曾经完全不通**的路径。C 源码单文件那种用法一直是好的，
# 所以这条路径坏了很久没人碰到 —— 直到你想"内核用汇编写、任务用 C 写"。
#
# 踩的是什么
# ----------
#   qbe 的 myrisc32 后端给函数标签**不发 `.globl`**（myrisc32/emit.c 的
#   myrisc32_emitfn()，原注释就写着 "no .globl"）。而链接器的可见性规则是
#   "本 .o 的符号全可见，别人的**只认 global**"（ldcore.c 的 find_symbol）：
#
#       static bool find_symbol(..., size_t self, ...) {
#           if (symtab_find(&objs[self]->syms, name, addr)) return true;   // 自己：全部
#           for (...) if (symtab_find_global(&objs[o]->syms, name, addr)) return true;
#       }
#
#   于是"C 里定义、汇编里引用"的函数，在汇编那个 .o 看来是未定义符号。症状是
#   链接期一句 `错误：link2_asm.mo:N 未定义符号 'c_callback'`，指不到真正的原因。
#
#   对照：**数据**定义走 qbe 核心的通用 emitlnk()，那里一直有
#   `if (l->export) fprintf(f, ".globl ...")`（qbe-1.2/emit.c:55）。函数这条
#   是自己手写的，把同样的判断补上就对了 —— 依据 `fn->lnk.export`，它由 cproc
#   的 `if (global) puts("export")`（cproc/qbe.c:1395）决定，所以 static 函数
#   仍然是 local，两个 .o 里同名的 static 不会被 check_duplicate_globals 拦下。
#
#   同一个毛病还有个小的：crt0 的 `_start` 也补了 `.globl`。因为 `ld -e` 查
#   入口用的是 find_symbol(..., self=0, ...)，即"**0 号 .o** 的全部符号 + 其它
#   .o 的 global" —— 不标 global 的话，命令行里哪个 .mo 排第一会决定 -e 找不
#   找得到入口。
#
# 本测试盯什么
# ------------
#   **双向**都要跨 .mo，只测一个方向挡不住回退：
#       main -> asm_helper      汇编定义、C 调用    -> link2_asm.s 手写 .globl
#       asm_helper -> c_callback C 定义、汇编调用    -> 本次修复自动发的 .globl
#   把 myrisc32/emit.c 那三行改回去，本脚本在第 [5/6] 步就会红。
#
# 退出码：0 = LINK2 RESULT: PASS；1 = 编译/汇编/链接/仿真失败或有 FAIL
#=============================================================================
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

# ---- 工具链自动重编：qbe 改了源码不重编，测的就是旧二进制 ----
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
