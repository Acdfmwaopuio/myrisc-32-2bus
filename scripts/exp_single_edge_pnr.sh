#!/usr/bin/env bash
set -eu
REPO=/home/user/srcs/myrisc-32-2bus

# 0) 切到实验分支（master 干净，随时可切回）
cd "$REPO"
git switch exp/mcode-single-edge
git log --oneline -1          # 应看到 "实验：核内数据通路全部单沿化..."

# 1) 综合 + 布局布线（整板，约 10~15 分钟）
cd "$REPO/tops/dbg"
make pnr build_save=1 2>&1 | tee /tmp/pnr_single_edge.log
#   注：Makefile 的 pnr 规则没传 --freq，所以 log 里的 "PASS at 12.00 MHz"
#       是 nextpnr 的默认约束，没有验收意义；要看的是 "Max frequency"。

# 2) 关键指标：fmax
grep -n "Max frequency" /tmp/pnr_single_edge.log

# 3) 关键指标：关键路径的**边沿关系**（本次实验的成败判据）
grep -n "Critical path report for clock" /tmp/pnr_single_edge.log
#   期望：从 (posedge -> negedge) 变成 (posedge -> posedge)
#   若仍是 posedge -> negedge，说明还有别的跨沿路径在撑着

# 4) 完整关键路径（看起点/终点/延迟构成）
awk '/Critical path report/{p=1} p' /tmp/pnr_single_edge.log | head -60

# 5) 资源（确认 mcode 仍在 BSRAM，没退回分布式 ROM）
grep -A24 "Device utilisation" /tmp/pnr_single_edge.log | head -26
#   关注 BSRAM 一栏：应仍是 2/46 左右

