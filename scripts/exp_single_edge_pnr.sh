#!/usr/bin/env bash
# ============================================================================
#  核内单沿化实验 —— 综合/布线命令
#  分支：exp/mcode-single-edge
#  目的：看跨沿路径是否消失、fmax 是否提升（预估：半周期预算 -> 整周期）
#  ⚠ 跑之前先确认在实验分支上；master 未被改动。
# ============================================================================
set -eu
REPO=/home/user/srcs/myrisc-32-2bus

# ---- 0) 切到实验分支（master 干净，随时可切回）----
cd "$REPO"
git switch exp/mcode-single-edge
git log --oneline -1          # 应看到 "实验：核内数据通路全部单沿化..."

# ---- 1) 综合 + 布局布线（整板，约 10~15 分钟）----
cd "$REPO/tops/dbg"
make pnr build_save=1 2>&1 | tee /tmp/pnr_single_edge.log
#   注：Makefile 的 pnr 规则没传 --freq，所以 log 里的 "PASS at 12.00 MHz"
#       是 nextpnr 的默认约束，没有验收意义；要看的是 "Max frequency"。

# ---- 2) 关键指标：fmax ----
grep -n "Max frequency" /tmp/pnr_single_edge.log

# ---- 3) 关键指标：关键路径的**边沿关系**（本次实验的成败判据）----
grep -n "Critical path report for clock" /tmp/pnr_single_edge.log
#   期望：从 (posedge -> negedge) 变成 (posedge -> posedge)
#   若仍是 posedge -> negedge，说明还有别的跨沿路径在撑着

# ---- 4) 完整关键路径（看起点/终点/延迟构成）----
awk '/Critical path report/{p=1} p' /tmp/pnr_single_edge.log | head -60

# ---- 5) 资源（确认 mcode 仍在 BSRAM，没退回分布式 ROM）----
grep -A24 "Device utilisation" /tmp/pnr_single_edge.log | head -26
#   关注 BSRAM 一栏：应仍是 2/46 左右

# ---- 6) 与基线对照（master，方法完全相同）----
#   cd $REPO && git switch master && cd tops/dbg && \
#     make pnr build_save=1 2>&1 | tee /tmp/pnr_master.log
#   基线已知：cpu_clk fmax = 28.60 MHz，关键路径 17.48 ns，posedge -> negedge
#   对比项：fmax / 关键路径边沿 / 总延迟 / 资源

# ============================================================================
#  实验结果（2026-10-02 实测；同一套 tops/dbg、同一个 cpu_clk 约束）
# ----------------------------------------------------------------------------
#   方案                          关键路径边沿        fmax       关键路径延迟
#   master 基线                   posedge -> negedge  28.60 MHz  17.48 ns（半周期预算）
#   核单沿化（intr_ctrl 之前）     negedge -> posedge  26.23 MHz  19.06 ns（半周期预算）
#   核 + intr_ctrl 单沿化（本分支）posedge -> posedge  40.55 MHz  24.66 ns（整周期预算）
#
#   ★ 判据达成：卡住 fmax 的 cross-edge 路径消失了。前两轮的关键路径都是
#     "negedge 触发器 -> posedge 触发器"，只能按半个周期结算（17.48 / 19.06 ns
#     分别是 28.60 / 26.23 MHz 的一半周期）；现在这条换成了一条 24.66 ns 的
#     **整周期**路径，于是 28.60 -> 40.55 MHz（+42%）。
#
#   ★ 证据：11:55 那轮的网表里还有 soc.ic.irqs_DFFNRE / isr_global_en_DFFNRE /
#     req_rdata_DFFNRE（negedge），12:21 这轮 soc.ic 里 **一个 DFFN 都没有**、
#     只剩 isr_addr[*]_DFFE（posedge）—— 说明这份 log 确实对应 907c475 的改动。
#
#   新关键路径 24.66 ns = 11.03 ns logic + 13.63 ns routing；
#     起点 soc.dm.rm_DFFR_Q.Q（调试模块的 rm，不是 cpu_clk 域的核内逻辑），
#     终点 soc.cu.pc.data_DFFRE_Q_14.CE —— 还是 PC 那串深层 CE 链
#     （root cause 是 yosys opt_dff 把条件写折叠进 CE，见 regf/pcptr 的历史讨论）。
#     下一步想再提 fmax，就该对这条 CE 链下手，而不是再找跨沿路径。
#
#   资源基本持平（与 26.23 那一轮比）：LUT4 11838->11979，MUX2_LUT5 3101->3126，
#     DFF 2469->2471，BSRAM 26，RAM16SDP4 24，IOB 10。intr_ctrl 单沿化本身
#     只多出 ~140 个 LUT4。
#
#   上板：人已实测，现象正确。
#   本轮 log 留在 /tmp/pnr_single_edge_v3.log（上一轮 /tmp/pnr_single_edge.log）。
# ============================================================================
