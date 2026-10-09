#!/usr/bin/env bash
#=============================================================================
# sim_defs.sh -- CPU 级 autotest 共用的**仿真期宏默认值**（唯一一份真相）
#
# 为什么要有这个文件
# ------------------
#   板级默认配置在 tops/dbg/Makefile 里：`make full`
#     = -D DBG + 乘除法 + 用户 UART + **总线寄存器片（-D BUS_PIPE）**
#   而 CPU 级 runner 各自有一串宏 `EXTRA_DEFS`。两者会漂 —— 一旦漂了，就会出现
#   最坏的一种情况：**烧到板子上的那个配置没人测**。
#
#   这不是假想的：2026-10-09 那个"总线寄存器片每个事务白烧 2 拍"的时序 bug，
#   就**只有**在 -D BUS_PIPE 下才测得出来（不带它时那两级状态机与那两个
#   FF 根本不在网表里，单测全绿）。当时靠人肉加 EXTRA_DEFS 才发现。
#
#   所以这里把**板级关心的那个开关**也设成仿真默认，思路与 rtl_srcs.sh 一致：
#   只在一份地方定义，各 runner source 一次，别把 `-D BUS_PIPE` 抄 19 遍。
#
# 谁 source 它
# ------------
#   * rtl_srcs.sh 顶部会 source 一次（因此 16 个用共用清单的 runner 自动拿到）；
#   * 另外 3 个自带源清单的（run_dma / run_owner / run_ramwin）各自 source 一次。
#   run_pic（只验编译器，不编 RTL）与 run_uart（只编串口设备，不含 soc_v2）
#   不 source —— 那个宏对它们没有意义。
#
# 用法（runner 里，$DIR 必须先算好）
# -----------------------------------
#   . "$DIR/sim_defs.sh"        # 定义/补全 EXTRA_DEFS
#   iverilog ... ${EXTRA_DEFS:-} ...
#
# 关掉总线寄存器片（跑"不带片"的对照）：
#   BUS_PIPE_DEF= bash test-instr/autotest/run_owner.sh
# 整体覆盖（自己的开关会**追加**在默认后面）：
#   EXTRA_DEFS="-D FOO" bash test-instr/autotest/run_owner.sh
#
# ⚠ 重复 source 是安全的（幂等保护）——run_blink2/run_timer_cpu 会 source
#   rtl_srcs.sh 两次。
#=============================================================================

# 已经并过了就直接返回（幂等）
if [ -n "${SIM_DEFS_APPLIED:-}" ]; then
   return 0 2>/dev/null || true
fi
SIM_DEFS_APPLIED=1

# 板级默认开关。用 `-`（而不是 `:-`）展开，所以**显式给空值也算数**：
#   BUS_PIPE_DEF=   -> 空 -> 不带 -D BUS_PIPE，也就是跑"不带片"的对照
BUS_PIPE_DEF="${BUS_PIPE_DEF--D BUS_PIPE}"

# 并进 EXTRA_DEFS：调用者已经给的额外开关保留。
# ⚠ 各 runner 用的是 `${EXTRA_DEFS:-}`（**空串也算"没给"**），所以这里
#   在 EXTRA_DEFS 为空时不要留下一个裸空格 —— 否则空值会被当成"给了"。
if [ -n "$BUS_PIPE_DEF" ] && [ -n "${EXTRA_DEFS:-}" ]; then
   EXTRA_DEFS="$EXTRA_DEFS $BUS_PIPE_DEF"
elif [ -n "$BUS_PIPE_DEF" ]; then
   EXTRA_DEFS="$BUS_PIPE_DEF"
fi
