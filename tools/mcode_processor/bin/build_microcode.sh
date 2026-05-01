#!/bin/bash

# 微码编译自动化脚本
# 用法: ./build_microcode.sh [输入文件] [输出文件]

set -e  # 遇到错误立即退出

# 默认参数
INPUT_FILE="../code_src.txt"
OUTPUT_FILE="../hex_result.txt"
MACRO_FILE="../rules/macro_def.h"
RULE_FILE="../rules/signal_pos_map.txt"

# 临时文件
TEMP_DIR="/tmp/buildmcd"
PROCCED_CODE="$TEMP_DIR/procced_code.txt"
INT_POS_RESULT="$TEMP_DIR/int_pos_result.txt"

# 创建临时目录
mkdir -p "$TEMP_DIR"

# 解析命令行参数
while [[ $# -gt 0 ]]; do
    case $1 in
	--input)
            if [[ -n "$2" ]] && [[ "$2" != -* ]]; then
		INPUT_FILE="$2"
		shift
            else
		echo "错误: --input 缺少参数"
		exit 1
            fi
            ;;
	--output)
            if [[ -n "$2" ]] && [[ "$2" != -* ]]; then
		OUTPUT_FILE="$2"
		shift
            else
		echo "错误: --output 缺少参数"
		exit 1
            fi
            ;;
	--macro)
            if [[ -n "$2" ]] && [[ "$2" != -* ]]; then
		MACRO_FILE="$2"
		shift
            else
		echo "错误: --macro 缺少参数"
		exit 1
            fi
            ;;
	--rule)
            if [[ -n "$2" ]] && [[ "$2" != -* ]]; then
		RULE_FILE="$2"
		shift
            else
		echo "错误: --rule 缺少参数"
		exit 1
            fi
            ;;
	-h|--help)
            echo "微码编译自动化脚本"
            echo "用法: $0 [选项]"
            echo "选项:"
            echo "  --input 文件    输入源文件 (默认: $INPUT_FILE)"
            echo "  --output 文件   输出文件 (默认: $OUTPUT_FILE)"
            echo "  --macro 文件    宏定义文件 (默认: $MACRO_FILE)"
            echo "  --rule 文件     信号位置映射文件 (默认: $RULE_FILE)"
            exit 0
            ;;
	*)
            echo "未知参数: $1"
            echo "使用 -h 查看帮助"
            exit 1
            ;;
    esac
    shift
done

echo "=== 开始微码编译流程 ==="

# 阶段1: 宏预处理
echo "[1/3] 执行宏预处理..."
java MacroPreprocessor \
    --macro="$MACRO_FILE" \
    --input="$INPUT_FILE" \
    --output="$PROCCED_CODE"

# 阶段2: 字符串到整数映射
echo "[2/3] 执行字符串映射..."
java StringToIntMapper \
    --src="$PROCCED_CODE" \
    --rule="$RULE_FILE" \
    --output="$INT_POS_RESULT"

# 阶段3: 二进制到十六进制转换
echo "[3/3] 生成十六进制机器码..."
java BinaryToHexConverter \
    --input="$INT_POS_RESULT" \
    --output="$OUTPUT_FILE"

# 清理临时文件
#rm -rf "$TEMP_DIR"

echo "=== 编译完成 ==="
echo "输出文件: $OUTPUT_FILE"
