#!/bin/sh
# RISC-V MMIO 测试运行脚本

set -e

QBE_DIR=$(dirname "$0")/../qbe-1.2
CPROC=$QBE_DIR/../cproc/cproc-qbe
QBE=$QBE_DIR/qbe
TEST_DIR=$(dirname "$0")

echo "========================================="
echo " RISC-V MMIO 测试套件"
echo "========================================="
echo ""

run_test() {
    local name=$1
    local file=$2
    
    echo "--- [$name] ---"
    echo ""
    
    # 生成 RISC-V 汇编
    $CPROC "$file" 2>/dev/null | $QBE -t rv64 -o /tmp/rv64_"$name".s 2>&1
    
    if [ $? -eq 0 ]; then
        echo "  ✅ 编译成功"
        # 统计 volatile load 数量
        LOADS=$(grep -c "lw" /tmp/rv64_"$name".s 2>/dev/null || echo 0)
        STORES=$(grep -c "sw\b" /tmp/rv64_"$name".s 2>/dev/null || echo 0)
        echo "     lw 指令: $LOADS"
        echo "     sw 指令: $STORES"
    else
        echo "  ❌ 编译失败"
    fi
    echo ""
}

run_test "test_mmio"   "$TEST_DIR/test_mmio.c"
run_test "test_poll"   "$TEST_DIR/test_poll.c"

echo "========================================="
echo " 反汇编详情"
echo "========================================="
echo ""
echo "--- test_mmio (RISC-V) ---"
grep -n "" /tmp/rv64_test_mmio.s 2>/dev/null | head -80
echo ""
echo "--- test_poll (RISC-V) ---"
grep -n "" /tmp/rv64_test_poll.s 2>/dev/null | head -100
