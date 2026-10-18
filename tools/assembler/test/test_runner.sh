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
    output_contains "帮助信息" "用法" -h
    expect_fail   "无参数报错"  "错误"
    expect_fail   "缺-i报错"    "错误" -o ${asm_test_prefix}/x.hex
    expect_fail   "无效格式"    "错误" -i "$TEST_DIR/test.asm" -o ${asm_test_prefix}/x.hex -f pdf
    expect_fail   "缺-o报错"    "错误" -i "$TEST_DIR/test.asm"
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
    srai r3, r2, 4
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
    expect_fail "#error" "预处理错误" -i ${asm_test_prefix}/_pp_err.asm -o /dev/null -f hex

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
    output_contains "输出 tok_org"  "tok_org"  -i "$TEST_DIR/test.asm" --lex
    output_contains "输出 tok_insn" "tok_insn" -i "$TEST_DIR/test.asm" --lex
    output_contains "输出 tok_imm"  "tok_imm"  -i "$TEST_DIR/test.asm" --lex
    output_not_contains "无 tok_comment" "tok_comment" -i "$TEST_DIR/test.asm" --lex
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

    # j 伪指令（2026-10-11 加）：无条件跳转 = `jal r0, r0, @label`。
    #   三件事一起盯：
    #     1) 和手写形式**逐字节相同**（纯文本展开，不许有任何差别）；
    #     2) 不写链接寄存器（第一操作数是 r0）—— 写错成 r1 就成了 call，
    #        会把 ra 踩掉，而且跳转本身还是对的，看反汇编才发现；
    #     3) `j t0, label` 必须**硬报错**。本机 `jal` 是
    #        `PC = past_pc + simm32 + R[rs1]`，若模板放行 rs1 就会写出
    #        "PC 相对 + 寄存器偏移" 那种形态 —— 和 jalr 的 @label 同类陷阱。
    cat > ${asm_test_prefix}/_pseudo_j.asm <<'EOF'
        .org 0x00
        j foo
        .org 0x40
foo:
        nop
EOF
    printf '        .org 0x00\n        jal r0, r0, @foo\n        .org 0x40\nfoo:\n        nop\n' \
        > ${asm_test_prefix}/_pseudo_j_ref.asm
    if expect_ok "j" -i ${asm_test_prefix}/_pseudo_j.asm \
                     -o ${asm_test_prefix}/_pseudo_j.hex -f hex && \
       expect_ok "j 的参考写法" -i ${asm_test_prefix}/_pseudo_j_ref.asm \
                     -o ${asm_test_prefix}/_pseudo_j_ref.hex -f hex; then
        if cmp -s ${asm_test_prefix}/_pseudo_j.hex ${asm_test_prefix}/_pseudo_j_ref.hex; then
            ok "j 与 jal r0, r0, @label 逐字节相同"
        else
            fail "j 的输出和手写形式不一致"
            diff ${asm_test_prefix}/_pseudo_j.hex ${asm_test_prefix}/_pseudo_j_ref.hex | head -4
        fi
        local j_dis
        j_dis=$("$AS_BIN" -d ${asm_test_prefix}/_pseudo_j.hex 2>/dev/null)
        if echo "$j_dis" | grep -qE '^[[:space:]]+jal zero,'; then
            ok "j → jal zero（不写链接寄存器）"
        else
            fail "j 没有展开成 jal zero（会把 ra 当成链接寄存器写掉）"
            echo "$j_dis" | head -4
        fi
    fi
    echo '    j t0, foo' > ${asm_test_prefix}/_pseudo_j_extra.asm
    expect_fail "j 多给操作数必须报错" "只接受" \
        -i ${asm_test_prefix}/_pseudo_j_extra.asm -o /dev/null -f hex
}

test_error_handling() {
    bold "=== 错误处理 ==="
    local tmp
    echo 'bad_insn r1, r0, r2' > ${asm_test_prefix}/_err_bad.asm
    expect_fail "未知指令报错" "未知指令" -i ${asm_test_prefix}/_err_bad.asm -o /dev/null -f hex
    echo 'addi r1' > ${asm_test_prefix}/_err_ops.asm
    expect_fail "操作数不足报错" "错误" -i ${asm_test_prefix}/_err_ops.asm -o /dev/null -f hex
    echo '.org notanumber' > ${asm_test_prefix}/_err_org.asm
    expect_fail ".org 无效参数" "错误" -i ${asm_test_prefix}/_err_org.asm -o /dev/null -f hex

    # ---- 16 位立即数越界必须报错（2026-10-18 起）----
    # 以前是 (int16_t) 强转：li 65535 -> addi -1（掩码失效）、li 70000 -> 4464，
    # 汇编成功但运行结果不对。这里把三条典型路径都钉住。
    echo 'li r7, 65535' > ${asm_test_prefix}/_err_imm_li.asm
    expect_fail "li 65535 越界报错" "超出 16 位有符号范围" \
        -i ${asm_test_prefix}/_err_imm_li.asm -o /dev/null -f hex
    echo 'li r9, 70000' > ${asm_test_prefix}/_err_imm_li2.asm
    expect_fail "li 70000 越界报错" "超出 16 位有符号范围" \
        -i ${asm_test_prefix}/_err_imm_li2.asm -o /dev/null -f hex
    echo 'addi r1, r0, 0x8000' > ${asm_test_prefix}/_err_imm_addi.asm
    expect_fail "addi 0x8000 越界报错" "超出 16 位有符号范围" \
        -i ${asm_test_prefix}/_err_imm_addi.asm -o /dev/null -f hex
    echo 'lw r1, r2, 70000' > ${asm_test_prefix}/_err_imm_lw.asm
    expect_fail "lw 偏移 70000 越界报错" "超出 16 位有符号范围" \
        -i ${asm_test_prefix}/_err_imm_lw.asm -o /dev/null -f hex

    # 边界值必须仍然合法：-32768 / 32767 / 负的十六进制
    echo 'li r1, -32768
    li r2, 32767
    li r3, -0x1000
    andi r4, r3, 0xFF' > ${asm_test_prefix}/_ok_imm_edge.asm
    expect_ok "16 位立即数边界值合法" \
        -i ${asm_test_prefix}/_ok_imm_edge.asm -o /dev/null -f hex
}

# `label + N` —— 重定位带 addend。
#
# 这条语法不是锦上添花：C 编译器访问常量下标的全局数组时发的就是
# `lui rd, sym+off` / `addi rd, rd, sym+off`。addend 丢了，`&sec[13]` 会被
# 编成 `&13`（读回随机内存），而且**汇编/链接全程不报错** —— 所以必须有测试
# 盯住字节层面的编码，光看"能编过"没有意义。
test_reloc_addend() {
    bold "=== label + N（重定位 addend）==="

    # sec 落在 0x800，取 sec+8 = 0x808：
    #   lui  r3, ...      uimm20 = (0x808 + 0x800) >> 12 = 1   -> 05 13 00 00
    #   addi r3, r3, ...  simm   = 0x808 符号扩展 = -2040(0xF808) -> 01 33 08 F8
    # 这条同时盯住 HI20 的 +0x800 补偿和 LO12 的符号扩展必须用**加了 addend
    # 之后**的地址来算 —— 二者不一致就是经典的高位/低位错配。
    cat > ${asm_test_prefix}/_addend.asm <<'EOF'
.org 0x0
    lui r3, sec+8
    addi r3, r3, sec+8
.org 0x800
sec:
    .byte 0
EOF
    local bin="${asm_test_prefix}/_addend.bin"
    if expect_ok "label+N 汇编" -i ${asm_test_prefix}/_addend.asm -o "$bin"; then
        local got
        got=$(od -An -tx1 -N8 "$bin" 2>/dev/null | tr -s ' ' | sed -e 's/^ //' -e 's/ $//')
        if [ "$got" = "05 13 00 00 01 33 08 f8" ]; then
            ok "label+N 编码 (HI20/LO12 都用 sec+8)"
        else
            fail "label+N 编码 (期望 '05 13 00 00 01 33 08 f8'，实际 '$got')"
        fi
    fi

    # 无空格写法 `sec+8` 和带空格 `sec + 8` 必须等价（词法器靠"上一个字符是不是
    # 标识符字符"区分 `label+N` 和立即数的正号）
    printf '.org 0x0\n    lui r3, sec + 8\n    addi r3, r3, sec + 8\n.org 0x800\nsec:\n    .byte 0\n' \
        > ${asm_test_prefix}/_addend_sp.asm
    local bin2="${asm_test_prefix}/_addend_sp.bin"
    if expect_ok "label + N（带空格）汇编" -i ${asm_test_prefix}/_addend_sp.asm -o "$bin2"; then
        local got2
        got2=$(od -An -tx1 -N8 "$bin2" 2>/dev/null | tr -s ' ' | sed -e 's/^ //' -e 's/ $//')
        if [ "$got2" = "05 13 00 00 01 33 08 f8" ]; then
            ok "label + N 与 label+N 编码一致"
        else
            fail "label + N 带空格 (期望 '05 13 00 00 01 33 08 f8'，实际 '$got2')"
        fi
    fi

    # lw/sw 的内存操作数也要带 addend（LO12 / LO16 两条路）
    echo 'lw r4, sec+4(sp)
    sw r4, sec+8(sp)
.org 0x800
sec:
    .byte 0' > ${asm_test_prefix}/_addend_mem.asm
    expect_ok "lw/sw label+N(sp)" -i ${asm_test_prefix}/_addend_mem.asm -o /dev/null -f hex

    # PC 相对分支的 addend：+4 应当让立即数正好大 4
    printf '.org 0x0\n    beq r5, r6, @lbl\n    nop\n    nop\nlbl:\n    nop\n' \
        > ${asm_test_prefix}/_addend_beq0.asm
    printf '.org 0x0\n    beq r5, r6, @lbl+4\n    nop\n    nop\nlbl:\n    nop\n' \
        > ${asm_test_prefix}/_addend_beq1.asm
    local b0="${asm_test_prefix}/_addend_beq0.bin" b1="${asm_test_prefix}/_addend_beq1.bin"
    if expect_ok "beq @lbl" -i ${asm_test_prefix}/_addend_beq0.asm -o "$b0" && \
       expect_ok "beq @lbl+4" -i ${asm_test_prefix}/_addend_beq1.asm -o "$b1"; then
        local w0 w1
        w0=$(od -An -tu4 -N4 "$b0" 2>/dev/null | tr -d ' ')
        w1=$(od -An -tu4 -N4 "$b1" 2>/dev/null | tr -d ' ')
        # 立即数占 bits[31:20]，所以 +4 的差应当是 4 << 20
        if [ "$((w1 - w0))" -eq $((4 << 20)) ]; then
            ok "beq @lbl+4 立即数 +4"
        else
            fail "beq @lbl+4 (w0=$w0 w1=$w1 差=$((w1 - w0))，期望 $((4 << 20)))"
        fi
    fi

    # 只有 `+ 立即数` 一种形状；别的形状必须报错而不是悄悄算错
    echo '    addi r3, r3, sec+r4' > ${asm_test_prefix}/_addend_bad.asm
    expect_fail "label+寄存器 报错" "立即数" \
        -i ${asm_test_prefix}/_addend_bad.asm -o /dev/null -f hex

    # 立即数的正号不能被这次改动吃掉（原来 `+5` 会走成空 lexeme 的 TOK_ERROR）
    echo '    addi r1, r0, +5' > ${asm_test_prefix}/_pos_imm.asm
    if expect_ok "正号立即数 +5" -i ${asm_test_prefix}/_pos_imm.asm -o /dev/null -f hex; then
        :
    fi
}

# auipc —— 编码与 lui **逐位同形**，语义却是 PC 相对。
#
# 这里只盯**汇编期**的字节：word = (imm20 << 12) | (rd << 8) | 0x09。
# "rd 等于本条指令地址" 是 RTL 的事，靠
# test-instr/autotest/run_auipc.sh（那里有负例：把微码的 abus_sel_past_pc
# 换成 abus_sel_pc，三个见证字会各偏 4）。
test_auipc() {
    bold "=== auipc（PC 相对取址）==="

    printf 'auipc r5, 0x12345\nauipc r0, 0\nauipc r15, 0xFFFFF\n' \
        > ${asm_test_prefix}/_auipc.asm
    local bin="${asm_test_prefix}/_auipc.bin"
    if expect_ok "auipc 汇编" -i ${asm_test_prefix}/_auipc.asm -o "$bin"; then
        # 期望（小端字节序）：
        #   r5 ,0x12345 -> 12345509
        #   r0 ,0       -> 00000009
        #   r15,0xFFFFF -> FFFFFF09   （imm 零扩展，0xFFFFF<<12 = 0xFFFFF000）
        local got
        got=$(od -An -tx1 -N12 "$bin" 2>/dev/null | tr -s ' \n' ' ' | sed -e 's/^ //' -e 's/ $//')
        if [ "$got" = "09 55 34 12 09 00 00 00 09 ff ff ff" ]; then
            ok "auipc 编码 = (imm20<<12)|(rd<<8)|0x09"
        else
            fail "auipc 编码 (期望 '09 55 34 12 09 00 00 00 09 ff ff ff'，实际 '$got')"
        fi
    fi

    # 和 lui 必须编码成同一形状但不同 opcode —— 这条守的是"别把两者并成一个"
    printf 'lui r5, 0x12345\n' > ${asm_test_prefix}/_lui_cmp.asm
    local lbin="${asm_test_prefix}/_lui_cmp.bin"
    if expect_ok "lui 对照" -i ${asm_test_prefix}/_lui_cmp.asm -o "$lbin"; then
        local lgot
        lgot=$(od -An -tx1 -N4 "$lbin" 2>/dev/null | tr -s ' \n' ' ' | sed -e 's/^ //' -e 's/ $//')
        if [ "$lgot" = "05 55 34 12" ]; then
            ok "lui 与 auipc 只差 opcode 字节（05 vs 09）"
        else
            fail "lui 对照 (期望 '05 55 34 12'，实际 '$lgot')"
        fi
    fi

    # 标签形式**不支持**：lui 的标签走 REL_HI20（绝对 + 0x800 补偿），
    # auipc 是 PC 相对，套上会偏 0x800 —— 所以单开 REL_PCREL_HI20，
    # 而且必须写 `@`（@ = PC 相对），裸标签会被当成别的意思拒掉。
    echo '    auipc r5, some_label' > ${asm_test_prefix}/_auipc_lbl.asm
    expect_fail "auipc 裸标签报错（要写 @label）" "期望立即数或 @标签" \
        -i ${asm_test_prefix}/_auipc_lbl.asm -o /dev/null -f hex

    # ── PC 相对取符号地址的一对 ─────────────────────────────────────
    #   auipc rN, @sym        REL_PCREL_HI20
    #   addi  rN, rN, @sym    REL_PCREL_LO12（必须紧跟上一行）
    # 这个用例的数是手算过、也上过仿真（run_auipc.sh 的 check4/check5）的。
    # **故意放在地址 0**：`.bin` 输出会把 .org 的空洞压掉（只写真实字节，
    # 不是稀疏文件），所以 `od -j 0x40` 跳洞是读不到的。
    # 本用例同时覆盖两条边：
    #   D  = 0x800 - 0 = 0x800
    #   hi = (0x800 + 0x800) >> 12 = 1        <- hi != 0
    #   lo = 0x800 - (1<<12) = -0x800         <- lo < 0
    #   -> 09 15 00 00   (auipc r5, 0x00001)
    #      01 55 00 f8   (addi  r5, r5, -0x800)
    printf '        auipc r5, @target\n        addi  r5, r5, @target\n.org 0x800\ntarget:\n        nop\n' \
        > ${asm_test_prefix}/_auipc_pair.asm
    local pbin="${asm_test_prefix}/_auipc_pair.bin"
    if expect_ok "auipc+addi 配对汇编" -i ${asm_test_prefix}/_auipc_pair.asm -o "$pbin"; then
        local pgot
        pgot=$(od -An -tx1 -N8 "$pbin" 2>/dev/null | tr -s ' \n' ' ' | sed -e 's/^ //' -e 's/ $//')
        if [ "$pgot" = "09 15 00 00 01 55 00 f8" ]; then
            ok "PC 相对配对编码 (hi=(D+0x800)>>12=1, lo=D-(hi<<12)=-0x800)"
        else
            fail "PC 相对配对编码 (期望 '09 15 00 00 01 55 00 f8'，实际 '$pgot')"
        fi
    fi

    # ⚠ 最要紧的一条：低位那条**前面不是 auipc** 时必须**硬报错**。
    #   这里是 addi 前面只有一条 lui —— 若链接器放过它，算出来的地址会
    #   以 lui 的地址为基址，静默偏掉，而且只在运行时才看得出来。
    printf '.org 0x40\n        lui   r5, 0x12345\n        addi  r5, r5, @target\n.org 0x800\ntarget:\n        nop\n' \
        > ${asm_test_prefix}/_auipc_lo_orphan.asm
    expect_fail "低位没紧跟 auipc 必须报错" "必须紧跟在配对的 auipc 后面" \
        -i ${asm_test_prefix}/_auipc_lo_orphan.asm -o /dev/null -f hex

    # 反例之二：整个文件的第一条就是低位（前面**没有字节**可回看）
    printf '        addi  r5, r5, @target\n.org 0x800\ntarget:\n        nop\n' \
        > ${asm_test_prefix}/_auipc_lo_first.asm
    expect_fail "低位在段首也必须报错" "前面没有指令" \
        -i ${asm_test_prefix}/_auipc_lo_first.asm -o /dev/null -f hex

    # 反例之三：两行的 addend 不一致。这时高 20 位和低 12 位是从**两个不同
    # 的地址**算出来的，拼起来是错的 —— 而且"汇编能过、链接也不报错"，
    # 只有跑起来地址才对不上。所以链接器专门校验这一条。
    printf '        auipc r5, @target\n        addi  r5, r5, @target+4\n.org 0x800\ntarget:\n        nop\n' \
        > ${asm_test_prefix}/_auipc_lo_mismatch.asm
    expect_fail "高低位 addend 不一致必须报错" "高/低位不一致" \
        -i ${asm_test_prefix}/_auipc_lo_mismatch.asm -o /dev/null -f hex

    # 正的对照组：两行**都**带 +4 时应该正常，且 rd == &target + 4
    #   D = (0x800+4) - 0 = 0x804；hi = (0x804+0x800)>>12 = 1；lo = 0x804-0x1000 = -0x7FC
    #   -> 09 15 00 00   auipc r5, 1
    #      01 55 04 F8   addi  r5, r5, -0x7FC
    printf '        auipc r5, @target+4\n        addi  r5, r5, @target+4\n.org 0x800\ntarget:\n        nop\n' \
        > ${asm_test_prefix}/_auipc_lo_sameadd.asm
    local sbin="${asm_test_prefix}/_auipc_lo_sameadd.bin"
    if expect_ok "两行都带 +4" -i ${asm_test_prefix}/_auipc_lo_sameadd.asm -o "$sbin"; then
        local sgot
        sgot=$(od -An -tx1 -N8 "$sbin" 2>/dev/null | tr -s ' \n' ' ' | sed -e 's/^ //' -e 's/ $//')
        if [ "$sgot" = "09 15 00 00 01 55 04 f8" ]; then
            ok "addend 一致时高/低位用同一个基址"
        else
            fail "addend 一致 (期望 '09 15 00 00 01 55 04 f8'，实际 '$sgot')"
        fi
    fi

    # 只写高 20 位（不配对）也必须能编过 —— 它是合法的单条指令，
    # 只是 rd 只有"4KB 页基址"的意义（低 12 位是 0）。
    echo '    auipc r5, @target' > ${asm_test_prefix}/_auipc_hi_only.asm
    printf '.org 0x800\ntarget:\n    nop\n' >> ${asm_test_prefix}/_auipc_hi_only.asm
    expect_ok "只写 auipc（高 20 位）" -i ${asm_test_prefix}/_auipc_hi_only.asm \
        -o /dev/null -f hex
}

# la / lla —— 汇编器伪指令，把"取符号地址"的两种语义分开：
#   la  rd, label -> auipc + addi（**PC 相对 / PIC**，C 后端用这个）
#   lla rd, label -> lui  + addi（**绝对地址 / 位置相关**，只给写死的绝对地址用）
#
# 这组测试盯三件事：
#   ① la 展开后与手写 auipc+addi 逐字节相同（qbe 以前自己拼那两行）；
#   ② lla 展开后与手写 lui+addi 逐字节相同；
#   ③ 两者都**不允许**把 @ 写进标签（@ 是 PC 相对记号，写错会变成别的意思，
#      这里靠下一层 lui/auipc 的解析硬报错，不静默放过）。
test_la() {
    bold "=== la / lla 伪指令（PIC vs 绝对地址）==="

    # target @ 0x800，本条指令 @ 0：
    #   la : D = 0x800-0 = 0x800；hi = (D+0x800)>>12 = 1；lo = -0x800
    #        -> 09 15 00 00  auipc r5, 1
    #           01 55 00 f8  addi  r5, r5, -0x800
    #   lla: hi = (0x800+0x800)>>12 = 1；lo = -0x800
    #        -> 05 16 00 00  lui   r6, 1
    #           01 66 00 f8  addi  r6, r6, -0x800
    printf '\t.text\n\t.globl _start\n_start:\n\tla  r5, target\n\tlla r6, target\n.org 0x800\ntarget:\n\tnop\n' \
        > ${asm_test_prefix}/_la.asm
    local labin="${asm_test_prefix}/_la.bin"
    if expect_ok "la/lla 汇编" -i ${asm_test_prefix}/_la.asm -o "$labin"; then
        local lgot
        lgot=$(od -An -tx1 -N16 "$labin" 2>/dev/null | tr -s ' \n' ' ' | sed -e 's/^ //' -e 's/ $//')
        if [ "$lgot" = "09 15 00 00 01 55 00 f8 05 16 00 00 01 66 00 f8" ]; then
            ok "la=auipc+addi（PC 相对），lla=lui+addi（绝对）"
        else
            fail "la/lla 展开 (期望 '09 15 00 00 01 55 00 f8 05 16 00 00 01 66 00 f8'，实际 '$lgot')"
        fi
    fi

    # la 必须与"手写 auipc+addi 一对"逐字节相同 —— 保证替换 qbe 后端时
    # 机器码不变（这是本次改动的关键判据：体积/指令序列不该有任何变化）。
    printf '\t.text\n\t.globl _start\n_start:\n\tauipc r5, @target\n\taddi r5, r5, @target\n.org 0x800\ntarget:\n\tnop\n' \
        > ${asm_test_prefix}/_la_manual.asm
    local mbin="${asm_test_prefix}/_la_manual.bin"
    if expect_ok "手写 auipc+addi 对照" -i ${asm_test_prefix}/_la_manual.asm -o "$mbin"; then
        # 只比前 8 字节（la 那两条）；两边文件尾部内容不同（一个有 lla/nop 填充）
        head -c 8 "$labin"  > ${asm_test_prefix}/_la_a8
        head -c 8 "$mbin"   > ${asm_test_prefix}/_la_b8 2>/dev/null
        if cmp -s ${asm_test_prefix}/_la_a8 ${asm_test_prefix}/_la_b8; then
            ok "la 与手写 auipc+addi 逐字节相同"
        else
            fail "la 与手写 auipc+addi 不同（la 侧='$(od -An -tx1 -N8 "$labin")'，手写='$(od -An -tx1 -N8 "$mbin")'）"
        fi
    fi

    # addend（标签 + N）两行都要带同一个偏移：la r5, target+4 -> lo 变成 -0x7FC
    printf '\t.text\n\t.globl _start\n_start:\n\tla r5, target+4\n.org 0x800\ntarget:\n\tnop\n' \
        > ${asm_test_prefix}/_la_addend.asm
    local abin="${asm_test_prefix}/_la_addend.bin"
    if expect_ok "la 带 +4 偏移" -i ${asm_test_prefix}/_la_addend.asm -o "$abin"; then
        local agot
        agot=$(od -An -tx1 -N8 "$abin" 2>/dev/null | tr -s ' \n' ' ' | sed -e 's/^ //' -e 's/ $//')
        if [ "$agot" = "09 15 00 00 01 55 04 f8" ]; then
            ok "la 的偏移两行一致（hi=1, lo=-0x7FC）"
        else
            fail "la 偏移 (期望 '09 15 00 00 01 55 04 f8'，实际 '$agot')"
        fi
    fi

    # 负例：la/lla 的标签**不带 @**。写 @ 时必须报错，不能静默变成别的语义。
    printf '    la r5, @target\n.org 0x800\ntarget:\n    nop\n' > ${asm_test_prefix}/_la_at.asm
    expect_fail "la 标签带 @ 必须报错" "错误" \
        -i ${asm_test_prefix}/_la_at.asm -o /dev/null -f hex

    printf '    lla r5, @target\n.org 0x800\ntarget:\n    nop\n' > ${asm_test_prefix}/_lla_at.asm
    expect_fail "lla 标签带 @ 必须报错" "错误" \
        -i ${asm_test_prefix}/_lla_at.asm -o /dev/null -f hex

    # 操作数个数：少了要报"缺少操作数"，多了要报"只接受 2 个"。
    printf '    la r5\n' > ${asm_test_prefix}/_la_few.asm
    expect_fail "la 缺操作数必须报错" "缺少操作数" \
        -i ${asm_test_prefix}/_la_few.asm -o /dev/null -f hex

    printf '    la r5, t, r6\nt:\n    nop\n' > ${asm_test_prefix}/_la_many.asm
    expect_fail "la 多给操作数必须报错" "只接受 2 个操作数" \
        -i ${asm_test_prefix}/_la_many.asm -o /dev/null -f hex
}

# 数据伪指令：.byte/.short/.word/.quad 的宽度、.balign 的对齐，
# 以及"不认识的伪指令"和"数据段的符号操作数"必须**硬报错**。
#
# 这组测试的由来（2026-10-06）：`.quad` 原来在 lexer 里不认识，而 parser 对
# 未知的 `.directive` 是**静默跳过**的（连操作数一起）—— 于是 qbe 给 long long
# 全局量和"文件作用域初始化指针"（`char *tbl[] = {..}`）发的 `.quad` 一个字节
# 都不发。后果不只是"值是 0"，是**布局错乱**：后面的符号直接顶上来，两个全局量
# 落到同一个地址，而汇编/链接全程没有任何提示。
test_data_directives() {
    bold "=== 数据伪指令（.byte/.short/.word/.quad/.balign）==="

    # 宽度 + 小端 + .balign 真的补字节：
    #   a: .quad 0x1122334455667788 -> 88 77 66 55 44 33 22 11   (8 字节)
    #   b: .short 0xBEEF            -> EF BE                      (2 字节，共 10)
    #   c: .balign 4                -> 10 补到 12：00 00
    #      .byte 0xAA               -> AA
    printf '.data\na:\n\t.quad 0x1122334455667788\nb:\n\t.short 0xBEEF\nc:\n\t.balign 4\n\t.byte 0xAA\n' \
        > ${asm_test_prefix}/_data1.asm
    local dbin="${asm_test_prefix}/_data1.bin"
    if expect_ok "数据伪指令汇编" -i ${asm_test_prefix}/_data1.asm -o "$dbin"; then
        local dgot
        dgot=$(od -An -tx1 -N13 "$dbin" 2>/dev/null | tr -s ' \n' ' ' | sed -e 's/^ //' -e 's/ $//')
        if [ "$dgot" = "88 77 66 55 44 33 22 11 ef be 00 00 aa" ]; then
            ok ".quad/.short 小端 + .balign 补齐"
        else
            fail "数据伪指令 (期望 '88 77 66 55 44 33 22 11 ef be 00 00 aa'，实际 '$dgot')"
        fi
    fi

    # ⚠ 这条是本次修复的**回归判据**：`.quad 0` 必须真的占 8 字节。
    #   丢掉的话 `.byte 0xAA` 会紧跟在 a 后面 —— 文件只有 1 字节而不是 9，
    #   "两个符号重叠"就是这么来的。
    printf '.data\na:\n\t.quad 0\nb:\n\t.byte 0xAA\n' > ${asm_test_prefix}/_data2.asm
    local qbin="${asm_test_prefix}/_data2.bin"
    if expect_ok ".quad 占位" -i ${asm_test_prefix}/_data2.asm -o "$qbin"; then
        local qsz qgot
        qsz=$(stat -c%s "$qbin" 2>/dev/null || echo 0)
        qgot=$(od -An -tx1 -N9 "$qbin" 2>/dev/null | tr -s ' \n' ' ' | sed -e 's/^ //' -e 's/ $//')
        if [ "$qsz" = "9" ] && [ "$qgot" = "00 00 00 00 00 00 00 00 aa" ]; then
            ok ".quad 真的发 8 字节（后面的符号不会顶上来）"
        else
            fail ".quad 占位 (期望 9 字节 '00 00 00 00 00 00 00 00 aa'，实际 $qsz 字节 '$qgot')"
        fi
    fi

    # .byte/.word 的逗号列表（qbe 的 emit_str_as_bytes 就是 `.byte 97,98,...`）
    printf '.data\n\t.byte 1,2,3\n\t.word 0x0A0B0C0D\n' > ${asm_test_prefix}/_data3.asm
    local cbin="${asm_test_prefix}/_data3.bin"
    if expect_ok "逗号列表" -i ${asm_test_prefix}/_data3.asm -o "$cbin"; then
        local cgot
        cgot=$(od -An -tx1 -N7 "$cbin" 2>/dev/null | tr -s ' \n' ' ' | sed -e 's/^ //' -e 's/ $//')
        if [ "$cgot" = "01 02 03 0d 0c 0b 0a" ]; then
            ok ".byte 逗号列表 + .word 小端"
        else
            fail "逗号列表 (期望 '01 02 03 0d 0c 0b 0a'，实际 '$cgot')"
        fi
    fi

    # 数据段里的符号操作数：**硬报错**。它是绝对地址，要它工作得先有数据段
    # 重定位，而且和 PIC 冲突 —— 宁可汇编期拦住，也不要运行期读到野指针。
    echo '    .quad some_label' > ${asm_test_prefix}/_data_sym.asm
    expect_fail "数据段的符号操作数必须报错" "不能写符号" \
        -i ${asm_test_prefix}/_data_sym.asm -o /dev/null -f hex

    # 不认识的伪指令：同一类问题（静默丢字节）的总闸。以前是 `advance(p)` 放过。
    echo '    .fill 4,1,0' > ${asm_test_prefix}/_data_unk.asm
    expect_fail "不认识的伪指令必须报错" "不认识的伪指令" \
        -i ${asm_test_prefix}/_data_unk.asm -o /dev/null -f hex

    # `.end` 是显式认下来的标记（老测试文件里有），不产生字节也不报错
    printf '.text\n\t nop\n.end 0x00\n' > ${asm_test_prefix}/_data_end.asm
    expect_ok ".end 不报错也不产字节" -i ${asm_test_prefix}/_data_end.asm \
        -o /dev/null -f hex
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
test_reloc_addend
test_auipc
test_la
test_data_directives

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
    j done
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
       grep -q 'jal r0, r0, @done' ${asm_test_prefix}/_test_pp_pseudo.pp 2>/dev/null && \
       grep -q 'beq r5, r0, @done' ${asm_test_prefix}/_test_pp_pseudo.pp 2>/dev/null && \
       grep -q 'bneq r5, r0, @done' ${asm_test_prefix}/_test_pp_pseudo.pp 2>/dev/null; then
        ok "伪指令 PP 展开"
    else
        fail "伪指令 PP 展开 (内容不一致)"
    fi
    
    # CSR 家族伪指令：纯文本展开成 csrr / csrrw（CTX = CSR 0）。
    #   ⚠ 旧版 `swctx rs1, simm` 的**偏移形式没有** —— `csrrw` 的 12 位立即数槽
    #     被 CSR 号占了，而"先 addi 再 swctx"需要一个临时寄存器，伪指令悄悄改掉
    #     一个通用寄存器是不可接受的。真需要偏移就手写 `addi rT, rX, k` + `swctx rT`。
    echo '    swctx r5
    rdctx r3
    xchctx r7, r7
    xchctx r2, r6' > ${asm_test_prefix}/_test_csr_pseudo.asm
    "$AS_BIN" -i ${asm_test_prefix}/_test_csr_pseudo.asm -o ${asm_test_prefix}/_test_csr_pseudo.pp --pp >/dev/null 2>&1
    if grep -q 'csrrw r0, r5, r0, 0' ${asm_test_prefix}/_test_csr_pseudo.pp 2>/dev/null && \
       grep -q 'csrr r3, r0, 0'      ${asm_test_prefix}/_test_csr_pseudo.pp 2>/dev/null && \
       grep -q 'csrrw r7, r7, r0, 0' ${asm_test_prefix}/_test_csr_pseudo.pp 2>/dev/null && \
       grep -q 'csrrw r2, r6, r0, 0' ${asm_test_prefix}/_test_csr_pseudo.pp 2>/dev/null; then
        ok "CSR 伪指令 PP 展开"
    else
        fail "CSR 伪指令 PP 展开 (内容不一致)"
        cat ${asm_test_prefix}/_test_csr_pseudo.pp 2>/dev/null | head -6
    fi

    # 多给操作数必须硬报错。模板引擎是"每遇到一个占位符就取下一个操作数"，
    #   多出来的**静默丢掉** —— 于是 `mv r1, r2, r3` 变成 `addi r1, r2, 0`、
    #   `swctx r1, 5` 变成"切到 R[1]"并丢掉 5。这类"少干了一件事却看不出来"
    #   的错最难查，所以硬报。
    echo '    swctx r1, 5' > ${asm_test_prefix}/_test_extra_op.asm
    expect_fail "伪指令多给操作数必须报错" "只接受" \
        -i ${asm_test_prefix}/_test_extra_op.asm -o ${asm_test_prefix}/_test_extra_op.hex -f hex

    echo '    mv r1, r2, r3' > ${asm_test_prefix}/_test_extra_op2.asm
    expect_fail "mv 多给操作数必须报错" "只接受" \
        -i ${asm_test_prefix}/_test_extra_op2.asm -o ${asm_test_prefix}/_test_extra_op2.hex -f hex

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
