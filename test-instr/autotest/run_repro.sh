#!/usr/bin/env bash
#=============================================================================
# run_repro.sh -- 「循环被中断提前打断」的最小复现（仿真版）
#
#   bash test-instr/autotest/run_repro.sh
#
# 它跑 threads/repro_sim.c（C 的 busy_wait + threads/kernel.s 的调度器），
# 结果不走串口，由 repro_tb.v 直接从 RAM 里读。
#
# 和上板那份 threads/repro.c 是同一个内核问题的两条腿：
#   上板量到「中断关着线性、中断一开就乱」，这个仿真给出**PC 轨迹**，
#   用来定位到底是哪一步把执行流带偏的。
#
# 产物：
#   build/repro_sim.log      控制台输出（R[] / g_snap[] / 判定）
#   build/repro_trace.log    PC 轨迹：cyc,pc,opcode,isr_running,mpc,g_tick
#=============================================================================
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

# ⚠ 两个仿真参数是**有约束的**，2026-11 才把原因钉下来（见下），别随手改小：
#
#   ① TICK_CYCLES 必须**明显大于**"中断进入 + ISR + iret"的总拍数。
#      定时器是 `TIMER_EN|TIMER_PERIODIC|TIMER_IE`、周期 = TICK_CYCLES 拍，
#      而 isr_trivial 本体实测 239 拍（15 条指令，一半是 lw/sw，每条 ≈12~15 拍）。
#      原来默认 200 < 239：**ISR 还没退出来、定时器又到期了** —— iret 那一刻
#      中断已经是 pending 的，于是前台每条指令都被打断一次（中断风暴）。
#      症状：所有阶段读数全是 0、`D nop` 也跑不完，看着像"程序根本没跑"。
#      → 现在取 1200（≈5x 余量）。哪天 RTL 又变慢把 ISR 顶过 1200，同样的
#        症状会再来一次；调大这个值即可。
#   ② NLOOP 决定总拍数，tb 的超时上限是 MAXC=700000（见 repro_tb.v）。
#      调度器 ISR 开着时每圈 ≈1.5k 拍（两个线程各分一半 + 每次 tick 的现场
#      存取），NLOOP=2000 要 3M+ 拍、必然超时（症状：D 过了、A/B/E 全 0）。
#      → 现在取 300（总拍数 ≈445k），和 threads/README 里记录的实测对齐。
SIM_DEFS="${SIM_DEFS:--DTICK_CYCLES=1200 -DNLOOP=300}"
NLOOP="${NLOOP:-300}"

echo "== [1/4] 编译 + 汇编 + 链接 =="
if ! NAME=repro_sim SRC="$ROOT/threads/repro_sim.c" \
        ASM="$ROOT/threads/kernel.s $ROOT/threads/repro_probe.s" \
        CFLAGS="$SIM_DEFS" BUILD="$BUILD" \
        bash "$ROOT/threads/build.sh" >"$BUILD/repro_sim_build.log" 2>&1; then
    cat "$BUILD/repro_sim_build.log" >&2
    echo "REPRO RESULT: FAIL (build/link error)"; exit 1
fi
sed -n '/段布局/,/^$/p' "$BUILD/repro_sim_build.log" | head -6

python3 "$ROOT/tools/hex2words.py" "$BUILD/repro_sim.hex" \
        "$BUILD/repro_sim.words.hex" >/dev/null || {
    echo "REPRO RESULT: FAIL (hex2words)"; exit 1; }

# tb 里的符号地址全部由这里从**刚生成的 map** 里现取，避免"改了程序却对着
# 旧地址看"那种白折腾。取不到就直接失败，别猜。
sym() {
    awk -v n="$1" '$1 == n && $2 ~ /^0x/ { print $2; exit }' "$BUILD/repro_sim_ld.log"
}
ADDR_R=$(sym R);      ADDR_SNAP=$(sym g_snap)
ADDR_TICK=$(sym g_tick); ADDR_MEM=$(sym g_memctr)
for v in ADDR_R ADDR_SNAP ADDR_TICK ADDR_MEM; do
    eval "a=\$$v"
    if [ -z "$a" ]; then echo "!! 没在 map 里找到符号（$v）"; exit 1; fi
done
# ⚠ 传给 tb 的地址用**十进制**：iverilog 的 $value$plusargs("%h", integer) 对
#   "0x" 前缀不可靠，解析失败会把变量留成 x（现象：RAM 全读成 x）。
hex2dec() { printf '%d' "$((16#${1#0x}))"; }
D_R=$(hex2dec "$ADDR_R");     D_SNAP=$(hex2dec "$ADDR_SNAP")
D_TICK=$(hex2dec "$ADDR_TICK"); D_MEM=$(hex2dec "$ADDR_MEM")
echo "符号：R=$ADDR_R($D_R) g_snap=$ADDR_SNAP($D_SNAP) g_tick=$ADDR_TICK($D_TICK) g_memctr=$ADDR_MEM($D_MEM)"

echo "== [2/4] 编译仿真 =="
. "$DIR/rtl_srcs.sh"
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D USE_MULDIV ${EXTRA_DEFS:-} \
        -I "$ROOT/rtl-design" -s repro_tb -o "$BUILD/repro.vvp" \
        "$DIR/repro_tb.v" "${RTL_SRCS[@]}"; then
    echo "REPRO RESULT: FAIL (compile error)"; exit 1
fi

echo "== [3/4] 运行 =="
# ⚠ 必须 cd 到仓库根：mcode_ctrl_v2.v 里是 $readmemh("./data/mcode_init.hex")，
#   微码是从 rtl-design/data/ 读的，工作目录不对就整台 CPU 全是空微码。
cd "$ROOT" || exit 1
TMPDIR="$BUILD" vvp "$BUILD/repro.vvp" \
    "+hex=$BUILD/repro_sim.words.hex" \
    "+trace=$BUILD/repro_trace.log" \
    "+R=$D_R" "+SNAP=$D_SNAP" "+TICK=$D_TICK" "+MEM=$D_MEM" \
    "+nloop=$NLOOP" 2>&1 | tee "$BUILD/repro_sim.log"

echo "== [4/4] 结论 =="
if grep -q "^REPRO RESULT: PASS" "$BUILD/repro_sim.log"; then
    echo "==> EXIT 0 (PASS)"; exit 0
else
    echo "==> EXIT 1 (FAIL)"; exit 1
fi
