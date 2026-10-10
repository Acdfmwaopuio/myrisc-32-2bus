#!/bin/bash
# build_mcode.sh — 编译微码源文件并打包
# 用法:
#   ./build_mcode.sh                        # 全量编译并打包
#   ./build_mcode.sh --only "01 12 2F"     # 仅编译指定编号并打包
#   ./build_mcode.sh --clean                # 清理中间文件后退出
#   ./build_mcode.sh --help                 # 显示此帮助
#
# 编译流程:
#   1. 对 mcode_srcs/ 下每个文件执行:
#      MacroPreprocessor → StringToIntMapper → BinaryToHexConverter
#   2. mcode_packer.py 打包为 mcode_init.hex + oem.hex

set -e

PROJECT="$(cd "$(dirname "$0")/../.." && pwd)"
TOOL_DIR="$PROJECT/tools/mcode_processor"
SRC_DIR="$TOOL_DIR/mcode_srcs"
OUT_DIR="$TOOL_DIR/output"
BUILD_DIR="$TOOL_DIR/build"
CLASSPATH="$TOOL_DIR/bin"
MACRO="$TOOL_DIR/rules/macro_def.h"
SIGNAL="$TOOL_DIR/rules/signal_pos_map.txt"

# 处理选项
MODE="full"
SELECTED=()

while [ $# -gt 0 ]; do
    case "$1" in
        --clean)
            echo "清理构建目录: $BUILD_DIR"
            rm -rf "$BUILD_DIR"
            echo "清理输出目录: $OUT_DIR/*.hex"
            rm -f "$OUT_DIR"/*.hex
            echo "清理完成"
            exit 0
            ;;
        --only)
            MODE="only"
            shift
            while [ $# -gt 0 ] && [[ "$1" != --* ]]; do
                # 支持 "01 2F 20" 和 01 2F 20 两种输入
                for tok in $1; do
                    SELECTED+=("$tok")
                done
                shift
            done
            ;;
        --help|-h)
            sed -n '2,10p' "$0" | sed 's/^#//'
            exit 0
            ;;
        *)
            echo "未知选项: $1"
            echo "用法: $0 [--only \"01 12 ...\"] [--clean] [--help]"
            exit 1
            ;;
    esac
done

mkdir -p "$BUILD_DIR" "$OUT_DIR"

echo "=== 微码编译 ==="
echo "项目:  $PROJECT"
echo "源:    $SRC_DIR"
echo "输出:  $OUT_DIR"
echo ""

# 全量构建必须先清空 output/。
#   mcode_packer.py 是按**目录**打包的（它读 output/*.hex），不是按 mcode_srcs/。
#   所以删掉或改名一个微码源之后，output/ 里那份陈旧的 .hex 会被**静默地编回去** ——
#   2026-10-10 回退 swctx 时就踩到了：源文件已删，重编后 0x51 又出现在
#   oem.hex 里。--only 模式**不能**清，它靠的就是别的指令的既有产物。
if [ "$MODE" = "full" ]; then
    rm -f "$OUT_DIR"/*.hex
    echo "  已清空 $OUT_DIR/*.hex（全量构建；见脚本里这段的理由）"
    echo ""
fi

# 收集源文件
src_files=()
for f in "$SRC_DIR"/*; do [ -f "$f" ] && src_files+=("$f"); done

# 仅模式：过滤编号
if [ "$MODE" = "only" ]; then
    filtered=()
    for src in "${src_files[@]}"; do
        stem=$(basename "$src")
        code="${stem%%-*}"
        for sel in "${SELECTED[@]}"; do
            if [ "$code" = "$sel" ]; then
                filtered+=("$src")
                break
            fi
        done
    done
    src_files=("${filtered[@]}")
    echo "  增量编译: ${SELECTED[*]} → ${#src_files[@]} 个文件"
    echo ""
fi

n_total=${#src_files[@]}
total=0
ok=0
fail=0

for src in "${src_files[@]}"; do
    stem=$(basename "$src")
    total=$((total + 1))
    
    printf "  [%2d/%d] %-30s" "$total" "$n_total" "$stem"
    
    proc_out="$BUILD_DIR/${stem}_proc.txt"
    mapped_out="$BUILD_DIR/${stem}_mapped.txt"
    hex_out="$OUT_DIR/${stem}.hex"
    
    java -cp "$CLASSPATH" MacroPreprocessor \
        --macro="$MACRO" \
        --input="$src" \
        --output="$proc_out" 2>/dev/null
    
    java -cp "$CLASSPATH" StringToIntMapper \
        --src="$proc_out" \
        --rule="$SIGNAL" \
        --output="$mapped_out" 2>/dev/null
    
    java -cp "$CLASSPATH" BinaryToHexConverter \
        --input="$mapped_out" \
        --output="$hex_out" 2>/dev/null
    
    if [ -s "$hex_out" ]; then
        echo "✓"
        ok=$((ok + 1))
    else
        echo "✗"
        fail=$((fail + 1))
    fi
done

echo ""
echo "=== 编译统计 ==="
echo "  总计: $total"
echo "  成功: $ok"
echo "  失败: $fail"

if [ "$fail" -eq 0 ]; then
    echo ""
    echo "=== 打包 ==="
    cd "$PROJECT"
    python3 tools/mcode_processor/mcode_packer.py
fi

echo "=== 完成 ==="
exit $fail
