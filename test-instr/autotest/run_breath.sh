#!/usr/bin/env bash
#=============================================================================
# run_breath.sh -- 端到端（**C 版**）：C 程序生成波形数组，DMA 搬到 GPIO 做呼吸灯
#
#   bash test-instr/autotest/run_breath.sh
#
# 它验的是整条链：C 工具链（cproc → qbe → 汇编器）→ 微码 CPU → 北桥
# → DMA（cyclic + done 当节拍）→ GPIO 引脚上的波形。
#
# 为什么仿真里要把 HOLD 调小
# --------------------------
#   板上 HOLD=125（一级亮度 ≈16ms），一轮呼吸 127 级 ≈ 2.0 秒。
#   要在仿真里跑完整一轮就是 2700 万拍 —— 能跑，但没必要：判据全部是
#   **相对量**（占空比、每级写事务数），HOLD/SLOTS 只影响一级有多长，
#   不影响"升上去再降下来"这个形状。所以默认缩成
#   SLOTS=64 / DUTY_STEP=4 / HOLD=4（16 级亮度，一级几千拍），跑得快得多。
#   想按板上的参数跑：
#     SIM_SLOTS=256 SIM_HOLD=125 bash test-instr/autotest/run_breath.sh
#
# 退出码：0 = BREATH RESULT: PASS；1 = 编译/汇编/仿真失败
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

CC_DIR="$ROOT/tools/cproc-qbe-cc"
CPROC="$CC_DIR/cproc/cproc"
QBE="$CC_DIR/qbe-1.2/qbe"
CRT0="$CC_DIR/qbe-1.2/myrisc32/crt0.s"
AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
RTL_DIR="$ROOT/rtl-design"

# 程序源码：**与上板用的是同一份**（tops/dbg/prog/breath_dma.c），
# 这里只是多传一个 -D 把一级亮度缩短。
SRC="$ROOT/tops/dbg/prog/breath_dma.c"
SIM_HOLD="${SIM_HOLD:-4}"
SIM_SLOTS="${SIM_SLOTS:-64}"          # 一个 PWM 周期的槽数（默认 256）
SIM_DUTY_STEP="${SIM_DUTY_STEP:-4}"   # 每级亮度的槽数步进（默认 4）

make -s -C "$CC_DIR/qbe-1.2" >/dev/null || {
  echo "!! qbe 构建失败，先跑 make -C tools/cproc-qbe-cc/qbe-1.2 看错误" >&2; exit 1; }
make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

# 与根 Makefile 的 rtl_srcs 保持一致（不含板级顶层/测试台）
RTL_FILES="instruction_decoder.v pcptr.v cpu_2bus_ver.v instr_reg.v regf.v \
           mcode_ctrl_v2.v soc_v2.v intr_ctrl.v north_bridge_v2.v gpio_reg.v \
           bus_ctrl_reg.v dma_ctrl.v \
           alu.v div32.v mul32.v wide_ram.v ram_win_adapter.v"

echo "== [1/4] cproc : breath_dma.c -> .ssa（-DSLOTS=$SIM_SLOTS -DDUTY_STEP=$SIM_DUTY_STEP -DHOLD=$SIM_HOLD）=="
if ! "$CPROC" -emit-qbe -DSLOTS="$SIM_SLOTS" -DDUTY_STEP="$SIM_DUTY_STEP" \
        -DHOLD="$SIM_HOLD" "$SRC" -o "$BUILD/breath.ssa"; then
    echo "BREATH RESULT: FAIL (cproc error)"; exit 1
fi

echo "== [2/4] qbe : .ssa -> .asm（crt0 从 $CRT0 读）=="
if ! MYRISC32_CRT0="$CRT0" "$QBE" -o "$BUILD/breath.asm" "$BUILD/breath.ssa"; then
    echo "BREATH RESULT: FAIL (qbe error)"; exit 1
fi

echo "== [3/4] 汇编 : .asm -> 字节级 hex -> 字级 hex =="
if ! "$AS" -i "$BUILD/breath.asm" -o "$BUILD/breath.hex" -f hex; then
    echo "BREATH RESULT: FAIL (assemble error)"; exit 1
fi
python3 "$ROOT/tools/hex2words.py" "$BUILD/breath.hex" "$BUILD/breath_words.hex"

# 默认构建里乘除单元被裁掉（alu.v:62 的 USE_MULDIV）。本程序全靠指针/下标
# 步长 1 绕开乘法，所以这里应该一条乘除都没有。
if grep -qE "^[[:space:]]*(mul|mulu|div|divu|rem|remu)[[:space:]]" "$BUILD/breath.asm"; then
    echo "  !! 失败：生成的汇编里有乘除法，而默认构建裁掉了乘除单元"
    grep -nE "^[[:space:]]*(mul|mulu|div|divu|rem|remu)[[:space:]]" "$BUILD/breath.asm" | head -3
    echo "BREATH RESULT: FAIL (uses muldiv)"; exit 1
fi

echo "== [4/4] 编译仿真并运行 =="
srcs=()
for f in $RTL_FILES; do srcs+=("$RTL_DIR/$f"); done
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D sim -I "$RTL_DIR" \
        -DTB_SLOTS="$SIM_SLOTS" -DTB_DUTY_STEP="$SIM_DUTY_STEP" -DTB_HOLD="$SIM_HOLD" \
        -s breath_tb -o "$BUILD/breath.vvp" \
        "$DIR/breath_tb.v" "${srcs[@]}"; then
    echo "BREATH RESULT: FAIL (compile error)"; exit 1
fi

cd "$ROOT" || exit 1
# ⚠ 不要用 stdbuf：oss-cad-suite 是 appimage，它加载的 libstdbuf.so 要
#   GLIBC_2.38，而 appimage 自带的 libc 更旧，直接报错跑不起来。
#   vvp 的输出是块缓冲的，跑完才刷盘 —— 日志里看不到中间进度是正常的，
#   卡死由 tb 里的 STALL_CYC 判据兜底（不会真的挂住）。
TMPDIR="$BUILD" vvp "$BUILD/breath.vvp" \
    "+hex=$BUILD/breath_words.hex" 2>&1 | tee "$BUILD/breath.log"

if grep -q "^BREATH RESULT: PASS" "$BUILD/breath.log"; then
    echo "==> EXIT 0 (PASS)"
    exit 0
else
    echo "==> EXIT 1 (FAIL)"
    exit 1
fi
