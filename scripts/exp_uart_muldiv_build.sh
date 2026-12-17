#!/usr/bin/env bash
set -eu

REPO=/home/user/srcs/myrisc-32-2bus
BDIR=$REPO/tops/dbg
TAG=pico_dbg
LOG=/tmp/pnr_uart_muldiv.log
FLAGS="-D USE_USART -D USE_MULDIV"

cd "$BDIR"

# 0) 确认在哪条分支/哪个提交上（这次是 master，不是实验分支）
git -C "$REPO" log --oneline -1
git -C "$REPO" status --short

# 1) 删旧产物：flags 变了 make 不会自己重编（见文件头「三」）
rm -f "build/${TAG}_syn.json" "build/${TAG}_pnr.json" "build/${TAG}.fs"

# 2) 综合 + 布局布线 + 打包（整板，约 10~15 分钟）
#   ⚠ 千万别覆盖 extra_flags：tops/dbg/Makefile:62 的 -D DBG 会一起没掉，
#     DM 被整块裁掉，现象是"串口完全没反应"。只传 user_flags。
make bit build_save=1 user_flags="$FLAGS" 2>&1 | tee "$LOG"

# 3) 关键指标
echo "=== fmax（必须 >= 27 MHz，见文件头「二」）==="
grep -n "Max frequency for clock" "$LOG" || true
echo "=== 关键路径的边沿关系（退回 cross-edge 就说明乘除单元的 negedge 在拖后腿）==="
grep -n "Critical path report for clock" "$LOG" || true
echo "=== 资源（BSRAM 基线已占 26/46，LUT4 57%，看会不会爆）==="
grep -A24 "Device utilisation" "$LOG" | head -26 || true
echo "=== 比特流 ==="
ls -l "build/${TAG}.fs"

