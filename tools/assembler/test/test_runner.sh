#!/bin/bash
# MyRISC-32 汇编器自动化测试
#
# 用法: ./test/test_runner.sh          # 运行所有测试
#        ./test/test_runner.sh <类别>  # 运行指定类别
#
# 退出码: 全部通过=0, 有失败=1
set -uo pipefail

AS_BIN="${AS_BIN:-./bin/myrisc32-none-abi-as}"
TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
PASS=0
asm_test_prefix="${asm_test_prefix:-/tmp/asm_test}"
mkdir -p "$asm_test_prefix" 2>/dev/null
FAIL=0
FAIL_LIST=()

# ========== 辅助函数 ==========

green() { echo -e "\033[32m$1\033[0m"; }
red()   { echo -e "\033[31m$1\033[0m"; }
bold()  { echo -e "\033[1m$1\033[0m"; }

ok()    { PASS=$((PASS + 1)); echo "  $(green ✓) $1"; }
fail()  { FAIL=$((FAIL + 1)); FAIL_LIST+=("$1"); echo "  $(red ✗) $1"; }

# 运行 as，返回 (output, exitcode)
run_as() {
    local name="$1"; shift
    local output
    output=$("$AS_BIN" "$@" 2>&1)
    local rc=$?
    # 保存到临时变量以便检查
    echo "$output"
    return $rc
}

# 检查 as 退出码是否为 0
expect_ok() {
    local label="$1"; shift
    local output
    output=$("$AS_BIN" "$@" 2>&1)
    local rc=$?
    if [ "$rc" -eq 0 ]; then
        ok "$label"
        return 0
    else
        fail "$label (rc=$rc: ${output:0:80})"
        echo "  $output" | head -3
        return 1
    fi
}

# 检查 as 退出码非 0 且输出包含指定字符串
expect_fail() {
    local label="$1" needle="$2"; shift 2
    local output
    output=$("$AS_BIN" "$@" 2>&1)
    local rc=$?
    if [ "$rc" -eq 0 ]; then
        fail "$label (应失败但返回 0)"
        return 1
    fi
    if echo "$output" | grep -Fq "$needle"; then
        ok "$label"
        return 0
    else
        fail "$label (rc=$rc, 输出不含 '$needle')"
        echo "  $output" | head -5
        return 1
    fi
}

# 检查输出包含特定字符串（不关心退出码）
output_contains() {
    local label="$1" needle="$2"; shift 2
    local output
    output=$("$AS_BIN" "$@" 2>&1)
    if echo "$output" | grep -Fq "$needle"; then
        ok "$label"
    else
        fail "$label (输出不含 '$needle')"
        echo "  $output" | head -5
    fi
}

# 检查输出不包含特定字符串
output_not_contains() {
    local label="$1" needle="$2"; shift 2
    local output
    output=$("$AS_BIN" "$@" 2>&1)
    if echo "$output" | grep -Fq "$needle"; then
        fail "$label (输出包含 '$needle')"
    else
        ok "$label"
    fi
}

# ========== 分类测试 ==========

test_build_clean() {
    bold "=== 构建 ==="
    if make clean > /dev/null 2>&1; then ok "make clean"; else fail "make clean 失败"; fi
    if make all > /dev/null 2>&1; then ok "make all"; else fail "make all 失败"; fi
    if make clean all > /dev/null 2>&1; then ok "make clean all"; else fail "make clean all 失败"; fi
}

test_command_line() {
    bold "=== 命令行接口 ==="
    output_contains "帮助信息" "用法" "$AS_BIN" -h
    expect_fail   "无参数报错"  "错误" "$AS_BIN"
    expect_fail   "缺-i报错"    "错误" "$AS_BIN" -o ${asm_test_prefix}/x.hex
    expect_fail   "无效格式"    "错误" "$AS_BIN" -i "$TEST_DIR/test.asm" -o ${asm_test_prefix}/x.hex -f pdf
    expect_fail   "缺-o报错"    "错误" "$AS_BIN" -i "$TEST_DIR/test.asm"
}

test_normal_assembly() {
    bold "=== 正常汇编 ==="
    local t
    for t in "$TEST_DIR"/*.asm; do
        local name="$(basename "$t" .asm)"
        local out_hex="${asm_test_prefix}/as_test_${name}.hex"
        if expect_ok "$name" -i "$t" -o "$out_hex" -f hex; then
            if ! grep -q '@' "$out_hex" 2>/dev/null; then
                fail "$name (hex: 无有效内容)"
            fi
        fi
        if ! expect_ok "$name (bin)" -i "$t" -o "${asm_test_prefix}/as_test_${name}.bin"; then
            :
        fi
    done
}

test_alu() {
    bold "=== ALU 指令编码正确性 ==="
    cat > ${asm_test_prefix}/_alu_test.asm <<'EOF'
    nop
    iret
    addi r1, r0, 10
    shli r2, r1, 4
    add r4, r1, r2
    not r10, r9
    shl r8, r6, r7
    roli r3, r2, 4
EOF
    local hex_file="${asm_test_prefix}/_alu_test.hex"
    if ! expect_ok "alu_compile" -i ${asm_test_prefix}/_alu_test.asm -o "$hex_file" -f hex; then
        return
    fi
    if grep -q "00$" <(sed -n '6p' "$hex_file") 2>/dev/null; then ok "nop 编码"; else fail "nop 编码"; fi
    if grep -q '0A' "$hex_file" 2>/dev/null; then ok "addi imm=10"; else fail "addi imm=10 编码"; fi
    if grep -q '1F' "$hex_file" 2>/dev/null; then ok "not 编码"; else fail "not 编码"; fi
}

test_preprocessor() {
    bold "=== 预处理 ==="

    # #define
    echo '#define R1 r1
#define VAL 42
addi R1, r0, VAL' > ${asm_test_prefix}/_pp_def.asm
    if expect_ok "#define" -i ${asm_test_prefix}/_pp_def.asm -o ${asm_test_prefix}/_pp_def.hex -f hex; then
        if grep -q '2A' ${asm_test_prefix}/_pp_def.hex 2>/dev/null; then ok "#define 展开"; else fail "#define (未发现 0x2A)"; fi
    fi

    # #ifdef / #else / #ifndef
    echo '#define DEBUG
#ifdef DEBUG
addi r1, r0, 10
#else
addi r2, r0, 20
#endif
#ifdef RELEASE
addi r3, r0, 99
#endif
#ifndef MISSING
addi r4, r0, 1
#endif' > ${asm_test_prefix}/_pp_if.asm
    if expect_ok "#ifdef" -i ${asm_test_prefix}/_pp_if.asm -o ${asm_test_prefix}/_pp_if.hex -f hex; then
        local byte_lines
        byte_lines=$(grep -c '^[0-9A-F][0-9A-F]$' ${asm_test_prefix}/_pp_if.hex 2>/dev/null || echo 0)
        if [ "$byte_lines" -eq 8 ]; then ok "#ifdef/#else/#ifndef: 2条指令 (8字节)"; else fail "#ifdef: 期望8字节, 实际$byte_lines字节"; fi
    fi

    # #include
    echo 'addi r1, r0, 55' > ${asm_test_prefix}/_inc_body.asm
    printf '#include "%s/_inc_body.asm"\naddi r2, r0, 66\n' "$asm_test_prefix" > ${asm_test_prefix}/_pp_inc.asm
    if expect_ok "#include" -i ${asm_test_prefix}/_pp_inc.asm -o ${asm_test_prefix}/_pp_inc.hex -f hex; then
        local byte_lines
        byte_lines=$(grep -c '^[0-9A-F][0-9A-F]$' ${asm_test_prefix}/_pp_inc.hex 2>/dev/null || echo 0)
        if [ "$byte_lines" -eq 8 ]; then ok "#include: 2条指令 (8字节)"; else fail "#include: 期望8字节, 实际$byte_lines字节"; fi
    fi

    # #undef
    echo '#define FOO
#undef FOO
#ifdef FOO
addi r1, r0, 1
#endif' > ${asm_test_prefix}/_pp_undef.asm
    if expect_ok "#undef" -i ${asm_test_prefix}/_pp_undef.asm -o ${asm_test_prefix}/_pp_undef.hex -f hex; then
        if grep -q '@' ${asm_test_prefix}/_pp_undef.hex 2>/dev/null; then
            fail "#undef (不应有指令)"
        else
            ok "#undef 正确跳过"
        fi
    fi

    # #error
    echo '#error "test abort"' > ${asm_test_prefix}/_pp_err.asm
    expect_fail "#error" "预处理错误" "$AS_BIN" -i ${asm_test_prefix}/_pp_err.asm -o /dev/null -f hex

    # 注释剥离
    echo '// comment
addi r1, r0, 5  // inline
/* block */
addi r2, r0, 6' > ${asm_test_prefix}/_pp_comment.asm
    local pp_out
    pp_out=$("$AS_BIN" -i ${asm_test_prefix}/_pp_comment.asm -o ${asm_test_prefix}/_pp_comment.txt --pp 2>&1)
    if grep -q '//' ${asm_test_prefix}/_pp_comment.txt 2>/dev/null || grep -q '/\*' ${asm_test_prefix}/_pp_comment.txt 2>/dev/null; then
        fail "注释剥离 (输出含注释)"
    else
        ok "注释剥离"
    fi
}

test_lexer() {
    bold "=== 词法分析 ==="
    output_contains "输出 tok_org"  "tok_org"  "$AS_BIN" -i "$TEST_DIR/test.asm" --lex
    output_contains "输出 tok_insn" "tok_insn" "$AS_BIN" -i "$TEST_DIR/test.asm" --lex
    output_contains "输出 tok_imm"  "tok_imm"  "$AS_BIN" -i "$TEST_DIR/test.asm" --lex
    output_not_contains "无 tok_comment" "tok_comment" "$AS_BIN" -i "$TEST_DIR/test.asm" --lex
}

test_pseudo_instructions() {
    bold "=== 伪指令别名 ==="
    # shri → shli + bit5
    echo 'shri r1, r0, 2' > ${asm_test_prefix}/_pseudo_shri.asm
    if expect_ok "shri" -i ${asm_test_prefix}/_pseudo_shri.asm -o ${asm_test_prefix}/_pseudo_shri.hex -f hex; then
        if grep -q '22' ${asm_test_prefix}/_pseudo_shri.hex 2>/dev/null; then
            ok "shri → shli + bit5置位"
        else
            fail "shri bit5 未置位"
        fi
    fi
    echo 'shr r1, r0, r2' > ${asm_test_prefix}/_pseudo_shr.asm
    expect_ok "shr" -i ${asm_test_prefix}/_pseudo_shr.asm -o ${asm_test_prefix}/_pseudo_shr.hex -f hex

    # call 伪指令：必须展开成 **PC 相对** 的 `jal`，且 @label 解析出的目标要对。
    #   历史：它曾经是 `jalr r1, r0, @label`。@label 回填的是 PC 相对偏移 S−P
    #   （见 src/../ldcore.c apply_relocations），而 jalr 的基址是**寄存器**
    #   （PC = rs1 + imm）—— 于是 PC 变成 `label − 本条地址`，调用点不在地址 0
    #   就必然跳错；子程序前面恰好是空指令时还会"顺着掉进去"，看着像是对的。
    #   2026-10-02 改成 `jal r1, r0, @label`。这里做**汇编期**的廉价拦截；
    #   真跑起来的回归是仓库根的 `make jal-tb`（tops/dbg/prog/jal_call.s
    #   用的就是 call/ret 伪指令）。
    cat > ${asm_test_prefix}/_pseudo_call.asm <<'EOF'
        .org 0x00
        call foo
        .org 0x40
foo:
        nop
EOF
    if expect_ok "call" -i ${asm_test_prefix}/_pseudo_call.asm \
                      -o ${asm_test_prefix}/_pseudo_call.hex -f hex; then
        local call_dis
        call_dis=$("$AS_BIN" -d ${asm_test_prefix}/_pseudo_call.hex 2>/dev/null)
        if echo "$call_dis" | grep -qE '^[[:space:]]+jal ra,'; then
            ok "call → jal ra（PC 相对）"
        else
            fail "call 没展开成 jal ra（跳转目标会算成 label − 本条地址）"
            echo "$call_dis" | head -4
        fi
        # 0x00 处的 call foo、foo 在 0x40 -> 反汇编应当解析出目标 @0040
        if echo "$call_dis" | grep -q '@0040'; then
            ok "call 的目标解析到 @0040"
        else
            fail "call 的目标不是 @0040（@label 被当成偏移而不是目标地址）"
            echo "$call_dis" | head -4
        fi
    fi
}

test_error_handling() {
    bold "=== 错误处理 ==="
    local tmp
    echo 'bad_insn r1, r0, r2' > ${asm_test_prefix}/_err_bad.asm
    expect_fail "未知指令报错" "未知指令" "$AS_BIN" -i ${asm_test_prefix}/_err_bad.asm -o /dev/null -f hex
    echo 'addi r1' > ${asm_test_prefix}/_err_ops.asm
    expect_fail "操作数不足报错" "错误" "$AS_BIN" -i ${asm_test_prefix}/_err_ops.asm -o /dev/null -f hex
    echo '.org notanumber' > ${asm_test_prefix}/_err_org.asm
    expect_fail ".org 无效参数" "错误" "$AS_BIN" -i ${asm_test_prefix}/_err_org.asm -o /dev/null -f hex
}

test_hooks() {
    bold "=== 完整流水线 (PP → LEX → PARSE) ==="
    echo '#define BASE_ADDR 0x1000
.org BASE_ADDR
#define REG_DST r1
#define REG_SRC r0
addi REG_DST, REG_SRC, 255' > ${asm_test_prefix}/_hook_test.asm

    local hex_out="${asm_test_prefix}/_hook_test.hex"
    local pp_out="${asm_test_prefix}/_hook_test.pp"
    if ! expect_ok "hooks_pp" -i ${asm_test_prefix}/_hook_test.asm -o "$pp_out" --pp; then
        fail "完整流水线 (PP阶段失败)"; return
    fi
    if grep -q 'BASE_ADDR' "$pp_out" 2>/dev/null; then
        fail "宏未展开"; return
    fi
    ok "PP输出无未展开的宏"

    if expect_ok "hooks_as" -i ${asm_test_prefix}/_hook_test.asm -o "$hex_out" -f hex; then
        if grep -q '@00001000' "$hex_out" 2>/dev/null; then
            ok ".org 宏展开"
        else
            fail ".org 宏展开失败"
            cat "$hex_out"
            return
        fi
        if grep -q 'FF' "$hex_out" 2>/dev/null; then
            ok "addi 宏展开"
        else
            fail "addi 宏展开失败"
        fi
    fi
}

# ========== 主入口 ==========

cd "$TEST_DIR/.."
bold "━━━ MyRISC-32 汇编器测试 ━━━"
echo "as: $AS_BIN ($("$AS_BIN" -h 2>&1 | head -1))"
echo

if [ ! -x "$AS_BIN" ]; then
    red "错误: $AS_BIN 不存在或不可执行"; exit 1
fi

#test_build_clean 不要取消注释：不然会非常消耗硬盘！！！
test_command_line
test_normal_assembly
test_alu
test_preprocessor
test_lexer
test_pseudo_instructions
test_error_handling
test_hooks

test_abi_pseudo() {
    bold "=== ABI 别名 + 伪指令 ==="
    
    # ABI 寄存器别名汇编
    echo '    addi ra, sp, -16
    sw ra, sp, 0
    addi a0, zero, 10
    addi a1, zero, 20
    add a0, a0, a1
    lw ra, sp, 0
    addi sp, sp, 16
    jalr zero, ra, 0' > ${asm_test_prefix}/_test_abi.asm
    expect_ok "ABI 寄存器别名" -i ${asm_test_prefix}/_test_abi.asm -o ${asm_test_prefix}/_test_abi.hex -f hex
    
    # 伪指令 PP 展开
    echo '    mv a0, t0
    li s1, 255
    push ra
    pop s2
    ret
    call done
    beqz a0, done
    bnez a0, done
    jr ra
done:
    ret' > ${asm_test_prefix}/_test_pp_pseudo.asm
    local pp_out
    pp_out="$("$AS_BIN" -i ${asm_test_prefix}/_test_pp_pseudo.asm -o ${asm_test_prefix}/_test_pp_pseudo.pp --pp 2>&1)"
    if grep -q 'addi r5, r13, 0' ${asm_test_prefix}/_test_pp_pseudo.pp 2>/dev/null && \
       grep -q 'addi r10, r0, 255' ${asm_test_prefix}/_test_pp_pseudo.pp 2>/dev/null && \
       grep -q 'sw r1, r2, 0' ${asm_test_prefix}/_test_pp_pseudo.pp 2>/dev/null && \
       grep -q 'lw r11, r2, 0' ${asm_test_prefix}/_test_pp_pseudo.pp 2>/dev/null && \
       grep -q 'jalr r0, r1, 0' ${asm_test_prefix}/_test_pp_pseudo.pp 2>/dev/null && \
       grep -q 'jal r1, r0, @done' ${asm_test_prefix}/_test_pp_pseudo.pp 2>/dev/null && \
       grep -q 'beq r5, r0, @done' ${asm_test_prefix}/_test_pp_pseudo.pp 2>/dev/null && \
       grep -q 'bneq r5, r0, @done' ${asm_test_prefix}/_test_pp_pseudo.pp 2>/dev/null; then
        ok "伪指令 PP 展开"
    else
        fail "伪指令 PP 展开 (内容不一致)"
    fi
    
    # 伪指令汇编 (rN 格式)
    echo '    mv r1, r2
    li r3, 100
    ret
    beqz r1, end
end:
    nop' > ${asm_test_prefix}/_test_pseudo_rn.asm
    expect_ok "伪指令 (rN 格式)" -i ${asm_test_prefix}/_test_pseudo_rn.asm -o ${asm_test_prefix}/_test_pseudo_rn.hex -f hex
    
    # 指令名作标签 (如 add:)
    echo '    jal ra, zero, @add
    nop
add:
    nop' > ${asm_test_prefix}/_test_insn_label.asm
    expect_ok "指令名作标签" -i ${asm_test_prefix}/_test_insn_label.asm -o ${asm_test_prefix}/_test_insn_label.hex -f hex
    
    # 负立即数
    echo '    addi r1, r0, -1
    addi r2, r1, -128' > ${asm_test_prefix}/_test_neg_imm.asm
    expect_ok "负立即数" -i ${asm_test_prefix}/_test_neg_imm.asm -o ${asm_test_prefix}/_test_neg_imm.hex -f hex
}

test_abi_pseudo

echo
bold "━━━━━━━━━━━━━━━━━━━━━━━━"
echo "总计: $((PASS + FAIL)) | $(green "$PASS 通过") | $(red "$FAIL 失败")"
echo

if [ "$FAIL" -gt 0 ]; then
    bold "失败列表:"
    for f in "${FAIL_LIST[@]}"; do echo "  $(red ✗) $f"; done
    echo
    exit 1
fi
exit 0
