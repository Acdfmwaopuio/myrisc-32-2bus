#!/usr/bin/env bash
# MyRISC-32 仿真清理脚本
# 杀掉所有自己启动的 vvp 和 cat 进程，清理 FIFO/临时文件

set -e

PROJ_DIR="$(cd "$(dirname "$0")" && pwd)"
echo "=== MyRISC-32 仿真清理 ==="

# 1. 杀掉 vvp 进程（精确匹配进程名）
echo "[1/5] 终止 vvp 仿真进程..."
pkill -9 -x vvp 2>/dev/null && echo "  ✓ 已终止 vvp" || echo "  - 无运行中的 vvp"

# 2. 杀掉仿真相关的 cat 进程
#    cat > /tmp/debugger.fifo    (debugger-v2 命令输入)
#    cat > devices/virt-usart-term/in   (USART 键盘输入)
#    cat devices/virt-usart-term/out    (USART 输出显示)
echo "[2/5] 终止 USART 相关的 cat 进程..."
pkill -f "cat.*virt-usart-term" 2>/dev/null && echo "  ✓ 已终止 virt-usart-term cat" || echo "  - 无 USART cat"
pkill -f "cat.*debugger.fifo" 2>/dev/null && echo "  ✓ 已终止 debugger FIFO cat" || echo "  - 无 debugger cat"

# 3. 清理 VPI FIFO
rm -f /tmp/virt_term_in /tmp/virt_term_out 2>/dev/null || true
echo "[3/5] 已清理 VPI FIFO"

echo "=== 清理完成 ===
