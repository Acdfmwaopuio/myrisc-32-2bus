#!/bin/bash
# 自动回归测试脚本 — 演示 FIFO 脚本化调试
# 用法: ./tbs/debugger-v2/demo_regression.sh

set -e

cd /home/user/srcs/myrisc-32
PIDFILE=/tmp/vvp_demo.pid
rm -f /tmp/debugger.fifo

cleanup() {
    pkill -P $$ 2>/dev/null || true
    kill $(cat $PIDFILE 2>/dev/null) 2>/dev/null || true
    rm -f /tmp/debugger.fifo /tmp/vvp_demo.log $PIDFILE
}
trap cleanup EXIT

mkfifo /tmp/debugger.fifo

# 1) VVP 后台启动
timeout 12 vvp /tmp/dbgr_v2.vvp > /tmp/vvp_demo.log 2>&1 &
VVP_PID=$!
echo $VVP_PID > $PIDFILE
echo "[等待 VVP 启动...]"
sleep 3

# 2) 脚本化调试命令
{
    # Step 1: 执行 2 条指令，看看初始代码
    echo "n 2"
    sleep 0.5

    # Step 2: dump 寄存器确认状态
    echo "d r 5"
    sleep 0.3

    # Step 3: 注入值到 r5
    echo "w r 5 42"
    sleep 0.3

    # Step 4: 验证注入
    echo "d r 5"
    sleep 0.3

    # Step 5: 跳到 0x20 从那里继续
    echo "j 0x20"
    sleep 0.3

    # Step 6: 看看那条指令
    echo "d m 0x20 1"
    sleep 0.3

    # Step 7: 设断点跑
    echo "b s 4"
    echo "r"
    sleep 0.5

    # Step 8: 结束
    echo "q"
} > /tmp/debugger.fifo

echo "[等待结果...]"
wait $VVP_PID 2>/dev/null || true

# 3) 提取关键输出
echo ""
echo "========== 脚本化调试输出 =========="
grep "^>>\|^  bp\|^  r\." /tmp/vvp_demo.log | head -20
echo "===================================="
