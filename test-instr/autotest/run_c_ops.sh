#!/usr/bin/env bash
#=============================================================================
# run_c_ops.sh -- 新 ISA 指令（lbu/lb/lhu/lh/sh/srai/sra/sextb/sexth）的一键回归
#
#   bash test-instr/autotest/run_c_ops.sh
#
# 背景
# ----
#   2026-10 给 ISA 补了硬件指令，后端从"软件合成"改成"直接发指令"：
#     * lbu / lb ：字节零扩展 / 符号扩展（原 lb 改名 lbu，编码不变）
#     * lhu / lh ：半字零扩展 / 符号扩展
#     * sh       ：半字写
#     * srai/sra ：算术右移（立即数 / 寄存器移位量）
#     * sextb/sexth：独立 8/16→32 符号扩展
#     * andi/ori/xori（2026-10-18 晚）：逻辑立即数（复用 AND/OR/XOR + sximm16）
#
#   这些都是"**能编过但可能算错**"的地方，所以本测试是**跑仿真核对数值**，
#   不是只看编译是否成功。
#
# 它验的是
# --------
#   1. cproc → qbe → 汇编器 → 链接 全链条能过（补丁不把老代码搞坏）；
#   2. SSA 里**确实出现** loadsh / extsh / loadsb / extsb / sar（防止 C 被
#      常量折叠成空测试）；
#   3. asm 里出现 andi/ori/xori（常量逻辑真的走了立即数形式）；
#   4. 整机仿真里 27 个结果字全对（判据表见 c_ops_probe.c 头部）。
#
# 退出码：0 = 全过；1 = 有失败
# 产物都在 test-instr/autotest/build/（已被 .gitignore 忽略）
#   build/c_ops.asm / c_ops_ld.log / c_ops_words.hex / c_ops.vvp / c_ops.log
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
RTL_DIR="$ROOT/rtl-design"

# ---- 工具链会自动重编（后端源码改了必须重编，否则测的是旧 qbe）----
make -s -C "$ROOT/tools/cproc-qbe-cc/qbe-1.2" >/dev/null || {
  echo "!! qbe 构建失败，先跑 make -C tools/cproc-qbe-cc/qbe-1.2 看错误" >&2; exit 1; }
make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败" >&2; exit 1; }

echo "== [1/4] cproc : c_ops_probe.c -> .ssa =="
if ! "$CPROC" -emit-qbe "$DIR/c_ops_probe.c" -o "$BUILD/c_ops.ssa"; then
    echo "C_OPS RESULT: FAIL (cproc error)"; exit 1
fi

echo "== [2/4] qbe : .ssa -> .asm（应出现 lbu/lb/lhu/lh/sh/srai/sra/sextb/sexth）=="
if ! "$QBE" -o "$BUILD/c_ops.asm" "$BUILD/c_ops.ssa"; then
    echo "C_OPS RESULT: FAIL (qbe error)"; exit 1
fi

echo "== [3/4] 静态检查：新指令和符号扩展语义真的被用到了 =="
# 2026-10 起 ISA 原生支持 lbu/lb/lhu/lh/sh/srai，qbe 不再用 lb 拼 16 位读、
# 也不再合成 sar。这里检查 asm 里确实出现了这些新指令，防止 C 被常量折叠成空跑。
# 注意 `grep -w lb` 会同时匹配 lbu/lhu 里的 lb 前缀，必须用"整行助记符"匹配。
CNT() { grep -cE "^[[:space:]]*$1[[:space:]]" "$BUILD/c_ops.asm" 2>/dev/null || true; }
NSRAI=$(CNT srai); NLBU=$(CNT lbu); NLB=$(CNT lb); NLHU=$(CNT lhu); NLH=$(CNT lh); NSH=$(CNT sh)
if [ "${NSRAI:-0}" -lt 3 ]; then
    echo "  !! 只找到 ${NSRAI:-0} 处 srai（期望 >= 3）"; echo "C_OPS RESULT: FAIL (srai not exercised)"; exit 1
fi
if [ "${NLBU:-0}" -lt 1 ] || [ "${NLB:-0}" -lt 2 ] || [ "${NLHU:-0}" -lt 2 ] \
   || [ "${NLH:-0}" -lt 3 ] || [ "${NSH:-0}" -lt 3 ]; then
    echo "  !! 新 load/store 指令数量不足：lbu=$NLBU lb=$NLB lhu=$NLHU lh=$NLH sh=$NSH"
    echo "C_OPS RESULT: FAIL (new load/store not exercised)"; exit 1
fi
# 变量移位（R 型 sra）和独立符号扩展（sextb/sexth）也要真的出现
NSRA=$(CNT sra); NSXTB=$(CNT sextb); NSXTH=$(CNT sexth)
if [ "${NSRA:-0}" -lt 1 ] || [ "${NSXTB:-0}" -lt 1 ] || [ "${NSXTH:-0}" -lt 1 ]; then
    echo "  !! sra=$NSRA sextb=$NSXTB sexth=$NSXTH（期望各 >=1）"
    echo "C_OPS RESULT: FAIL (sra/sext not exercised)"; exit 1
fi
echo "  新指令：srai $NSRAI、sra $NSRA、lbu $NLBU、lb $NLB、lhu $NLHU、lh $NLH、sh $NSH、sextb $NSXTB、sexth $NSXTH"

# 逻辑立即数（andi/ori/xori）：C 里带常量掩码的 &/|/^ 必须走立即数形式，
# 否则说明后端常量路径退回了 li gp + 寄存器 op。
NANDI=$(CNT andi); NORI=$(CNT ori); NXORI=$(CNT xori)
if [ "${NANDI:-0}" -lt 1 ] || [ "${NORI:-0}" -lt 1 ] || [ "${NXORI:-0}" -lt 1 ]; then
    echo "  !! andi=$NANDI ori=$NORI xori=$NXORI（期望各 >=1）"
    echo "C_OPS RESULT: FAIL (andi/ori/xori not exercised)"; exit 1
fi
echo "  逻辑立即数：andi $NANDI、ori $NORI、xori $NXORI"

# loadsh / extsh 至少各出现一次，否则说明测试被折叠、测不到新实现。
NLSH=$(grep -cE '^[[:space:]]*%.*=[[:space:]]*[wl][[:space:]]+loadsh' "$BUILD/c_ops.ssa" || true)
NEXTSH=$(grep -cE '^[[:space:]]*%.*=[[:space:]]*[wl][[:space:]]+extsh' "$BUILD/c_ops.ssa" || true)
if [ "${NLSH:-0}" -lt 5 ]; then
    echo "  !! 只找到 ${NLSH:-0} 处 loadsh（期望 >= 5：全局/栈槽/指针三种地址）"
    echo "C_OPS RESULT: FAIL (loadsh not exercised)"; exit 1
fi
if [ "${NEXTSH:-0}" -lt 1 ]; then
    echo "  !! 没找到 extsh（测试没覆盖 16→32 符号扩展）"
    echo "C_OPS RESULT: FAIL (extsh not exercised)"; exit 1
fi

NLSB=$(grep -cE '^[[:space:]]*%.*=[[:space:]]*[wl][[:space:]]+loadsb' "$BUILD/c_ops.ssa" || true)
NEXTSB=$(grep -cE '^[[:space:]]*%.*=[[:space:]]*[wl][[:space:]]+extsb' "$BUILD/c_ops.ssa" || true)
if [ "${NLSB:-0}" -lt 2 ]; then
    echo "  !! 只找到 ${NLSB:-0} 处 loadsb（期望 >= 2）"
    echo "C_OPS RESULT: FAIL (loadsb not exercised)"; exit 1
fi
if [ "${NEXTSB:-0}" -lt 1 ]; then
    echo "  !! 没找到 extsb（测试没覆盖 8→32 符号扩展）"
    echo "C_OPS RESULT: FAIL (extsb not exercised)"; exit 1
fi
echo "  loadsh $NLSH 处、extsh $NEXTSH 处、loadsb $NLSB 处、extsb $NEXTSB 处"

# 注：不再用 "asm 里出现 shri ...,15" 判断 loadsh —— 符号扩展的实现细节
# 会变（现在是 shli 16 + shri 31），而且旧 qbe 在 loadsh 上会直接 die，
# 编不过本身就说明没重编。SSA 检查 + 仿真数值已经够了。

echo "== [4/4] 汇编 + 链接 + 整机仿真 =="
# crt0 是普通汇编（_start 在那儿），排第一个当输入；单文件直出 hex。
if ! "$AS" -i "$CRT0" -i "$BUILD/c_ops.asm" -o "$BUILD/c_ops.hex" -f hex; then
    echo "C_OPS RESULT: FAIL (assemble error)"; exit 1
fi
python3 "$ROOT/tools/hex2words.py" "$BUILD/c_ops.hex" "$BUILD/c_ops_words.hex"

. "$DIR/rtl_srcs.sh"
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D sim ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s c_ops_tb -o "$BUILD/c_ops.vvp" \
        "$DIR/c_ops_tb.v" "${RTL_SRCS[@]}"; then
    echo "C_OPS RESULT: FAIL (compile error)"; exit 1
fi

cd "$ROOT" || exit 1
TMPDIR="$BUILD" vvp "$BUILD/c_ops.vvp" \
    "+hex=$BUILD/c_ops_words.hex" 2>&1 | tee "$BUILD/c_ops.log"

if grep -q "^C_OPS RESULT: PASS" "$BUILD/c_ops.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
