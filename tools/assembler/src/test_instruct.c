// 指令注册表单元测试
// 测试语义类型与编码格式的分离设计

#include <stdio.h>
#include <string.h>
#include <stdbool.h>
#include "instruct_def.h"
#include "assemble_api.h"

static int tests_run = 0;
static int tests_passed = 0;
static int tests_failed = 0;

// 当前用例是否已经失败。ASSERT 失败时置位并 return 出该用例，
// RUN_TEST 据此决定计入“通过”还是“失败”——否则断言失败会被静默算成通过。
static bool current_failed = false;

#define TEST(name) static void name(void)
#define RUN_TEST(name) do { \
    tests_run++; \
    current_failed = false; \
    printf("  Running %s... ", #name); \
    name(); \
    if (current_failed) { \
        tests_failed++; \
        printf("✗\n"); \
    } else { \
        tests_passed++; \
        printf("✓\n"); \
    } \
} while(0)

#define ASSERT(cond, msg) do { \
    if (!(cond)) { \
        printf("✗ FAILED: %s\n", msg); \
        printf("    at %s:%d\n", __FILE__, __LINE__); \
        current_failed = true; \
        return; \
    } \
} while(0)

// ========== 测试用例 ==========

TEST(test_opcode_enum) {
    // 测试 opcode 枚举值
    ASSERT(OPCODE_NOP  == 0x00, "NOP opcode");
    ASSERT(OPCODE_ADDI == 0x01, "ADDI opcode");
    ASSERT(OPCODE_ADD  == 0x11, "ADD opcode");
    ASSERT(OPCODE_JALR == 0x20, "JALR opcode");
    ASSERT(OPCODE_BEQ  == 0x21, "BEQ opcode");
    ASSERT(OPCODE_LW   == 0x31, "LW opcode");
    ASSERT(OPCODE_LBU  == 0x32, "LBU opcode（原 lb，编码不变）");
    ASSERT(OPCODE_LB   == 0x33, "LB opcode（新，有符号）");
    ASSERT(OPCODE_LHU  == 0x34, "LHU opcode");
    ASSERT(OPCODE_LH   == 0x35, "LH opcode");
    ASSERT(OPCODE_SW   == 0x41, "SW opcode");
    ASSERT(OPCODE_SB   == 0x42, "SB opcode");
    ASSERT(OPCODE_SH   == 0x43, "SH opcode");
    ASSERT(OPCODE_SRAI == 0x19, "SRAI opcode");
    ASSERT(OPCODE_SRA  == 0x1E, "SRA opcode");
    ASSERT(OPCODE_SEXTB == 0x36, "SEXTB opcode");
    ASSERT(OPCODE_SEXTH == 0x37, "SEXTH opcode");
}

TEST(test_semantics_enum) {
    // 测试语义类型枚举
    ASSERT(INSN_SEM_NONE    == 0, "INSN_SEM_NONE");
    ASSERT(INSN_SEM_ALU_R   == 1, "INSN_SEM_ALU_R");
    ASSERT(INSN_SEM_ALU_I   == 2, "INSN_SEM_ALU_I");
    ASSERT(INSN_SEM_LOAD    == 3, "INSN_SEM_LOAD");
    ASSERT(INSN_SEM_STORE   == 4, "INSN_SEM_STORE");
    ASSERT(INSN_SEM_BRANCH  == 5, "INSN_SEM_BRANCH");
    ASSERT(INSN_SEM_JUMP    == 6, "INSN_SEM_JUMP");
    ASSERT(INSN_SEM_SPECIAL == 7, "INSN_SEM_SPECIAL");
    ASSERT(INSN_SEM_ZERO    == 9, "INSN_SEM_ZERO");
}

TEST(test_format_enum) {
    // 测试编码格式枚举
    ASSERT(FMT_NONE == 0, "FMT_NONE");
    ASSERT(FMT_R    == 1, "FMT_R");
    ASSERT(FMT_I    == 2, "FMT_I");
    ASSERT(FMT_SW   == 3, "FMT_SW");
    ASSERT(FMT_CSR  == 4, "FMT_CSR");
}

TEST(test_sem_info_table) {
    // 测试语义信息表
    ASSERT(g_insn_sem[INSN_SEM_ALU_R].format == FMT_R, "ALU_R format");
    ASSERT(g_insn_sem[INSN_SEM_ALU_R].num_operands == 3, "ALU_R operands");
    
    ASSERT(g_insn_sem[INSN_SEM_ALU_I].format == FMT_I, "ALU_I format");
    ASSERT(g_insn_sem[INSN_SEM_ALU_I].num_operands == 3, "ALU_I operands");
    
    ASSERT(g_insn_sem[INSN_SEM_LOAD].format == FMT_I, "LOAD format (reuse I)");
    ASSERT(g_insn_sem[INSN_SEM_LOAD].num_operands == 3, "LOAD operands");
    
    ASSERT(g_insn_sem[INSN_SEM_STORE].format == FMT_SW, "STORE format (reuse SW)");
    ASSERT(g_insn_sem[INSN_SEM_STORE].num_operands == 3, "STORE operands");
    
    ASSERT(g_insn_sem[INSN_SEM_BRANCH].format == FMT_SW, "BRANCH format (reuse SW)");
    ASSERT(g_insn_sem[INSN_SEM_BRANCH].num_operands == 3, "BRANCH operands");
    
    ASSERT(g_insn_sem[INSN_SEM_JUMP].format == FMT_I, "JUMP format (reuse I)");
    ASSERT(g_insn_sem[INSN_SEM_JUMP].num_operands == 3, "JUMP operands");
}

TEST(test_instruction_records) {
    // 测试指令记录表
    ASSERT(strcmp(INSN_NAME(OPCODE_NOP), "nop") == 0, "nop name");
    ASSERT(strcmp(INSN_NAME(OPCODE_ADDI), "addi") == 0, "addi name");
    ASSERT(strcmp(INSN_NAME(OPCODE_JALR), "jalr") == 0, "jalr name");
    ASSERT(strcmp(INSN_NAME(OPCODE_BEQ), "beq") == 0, "beq name");
}

TEST(test_semantics_mapping) {
    // 测试 opcode 到语义类型的映射
    ASSERT(INSN_SEM(OPCODE_NOP) == INSN_SEM_ZERO, "nop semantics");
    ASSERT(INSN_SEM(OPCODE_ADDI) == INSN_SEM_ALU_I, "addi semantics");
    ASSERT(INSN_SEM(OPCODE_ADD) == INSN_SEM_ALU_R, "add semantics");
    ASSERT(INSN_SEM(OPCODE_JALR) == INSN_SEM_JUMP, "jalr semantics (not R!)");
    ASSERT(INSN_SEM(OPCODE_BEQ) == INSN_SEM_BRANCH, "beq semantics (not SW!)");
    ASSERT(INSN_SEM(OPCODE_LW) == INSN_SEM_LOAD, "lw semantics");
    ASSERT(INSN_SEM(OPCODE_SW) == INSN_SEM_STORE, "sw semantics");
}

TEST(test_format_via_semantics) {
    // 测试通过语义类型获取编码格式
    ASSERT(INSN_FORMAT(OPCODE_NOP) == FMT_NONE, "nop format");
    ASSERT(INSN_FORMAT(OPCODE_ADDI) == FMT_I, "addi format");
    ASSERT(INSN_FORMAT(OPCODE_ADD) == FMT_R, "add format");
    
    // 关键测试：jalr 是 JUMP 语义，但复用 I-type 格式
    ASSERT(INSN_SEM(OPCODE_JALR) == INSN_SEM_JUMP, "jalr is JUMP");
    ASSERT(INSN_FORMAT(OPCODE_JALR) == FMT_I, "jalr uses I-type format");
    
    // 关键测试：beq 是 BRANCH 语义，但复用 SW-type 格式
    ASSERT(INSN_SEM(OPCODE_BEQ) == INSN_SEM_BRANCH, "beq is BRANCH");
    ASSERT(INSN_FORMAT(OPCODE_BEQ) == FMT_SW, "beq uses SW-type format");
    
    // lw 是 LOAD 语义，复用 I-type 格式
    ASSERT(INSN_SEM(OPCODE_LW) == INSN_SEM_LOAD, "lw is LOAD");
    ASSERT(INSN_FORMAT(OPCODE_LW) == FMT_I, "lw uses I-type format");
}

TEST(test_num_operands) {
    // 测试操作数数量
    ASSERT(INSN_NUM_OPS(OPCODE_NOP) == 0, "nop operands");
    ASSERT(INSN_NUM_OPS(OPCODE_ADDI) == 3, "addi operands");
    ASSERT(INSN_NUM_OPS(OPCODE_ADD) == 3, "add operands");
    ASSERT(INSN_NUM_OPS(OPCODE_NOR) == 3, "nor operands");
}

TEST(test_opcode_valid) {
    // 测试 opcode 有效性
    ASSERT(INSN_VALID(OPCODE_NOP) == true, "nop valid");
    ASSERT(INSN_VALID(OPCODE_ADDI) == true, "addi valid");
    ASSERT(INSN_VALID(0x99) == false, "undefined opcode invalid");
}

TEST(test_mnemonic_lookup) {
    // 测试助记符查找
    ASSERT(mnemonic_to_opcode("nop") == OPCODE_NOP, "lookup nop");
    ASSERT(mnemonic_to_opcode("addi") == OPCODE_ADDI, "lookup addi");
    ASSERT(mnemonic_to_opcode("jalr") == OPCODE_JALR, "lookup jalr");
    ASSERT(mnemonic_to_opcode("beq") == OPCODE_BEQ, "lookup beq");
    ASSERT(mnemonic_to_opcode("unknown") == OPCODE_UNKNOWN, "lookup unknown");
}

TEST(test_semantic_macros) {
    // 测试语义类型判断宏
    ASSERT(INSN_IS_ALU(OPCODE_ADD) == true, "add is ALU");
    ASSERT(INSN_IS_ALU(OPCODE_ADDI) == true, "addi is ALU");
    ASSERT(INSN_IS_ALU(OPCODE_LW) == false, "lw is not ALU");
    
    ASSERT(INSN_IS_BRANCH(OPCODE_BEQ) == true, "beq is BRANCH");
    ASSERT(INSN_IS_BRANCH(OPCODE_BGT) == true, "bgt is BRANCH");
    ASSERT(INSN_IS_BRANCH(OPCODE_JALR) == false, "jalr is not BRANCH");
    
    ASSERT(INSN_IS_JUMP(OPCODE_JALR) == true, "jalr is JUMP");
    ASSERT(INSN_IS_JUMP(OPCODE_BEQ) == false, "beq is not JUMP");
    
    ASSERT(INSN_IS_LOAD(OPCODE_LW) == true, "lw is LOAD");
    ASSERT(INSN_IS_STORE(OPCODE_SW) == true, "sw is STORE");
}

TEST(test_format_reuse) {
    // 测试格式复用
    // JUMP 和 ALU_I 都使用 FMT_I
    ASSERT(INSN_FORMAT(OPCODE_JALR) == FMT_I, "jalr uses I-type");
    ASSERT(INSN_FORMAT(OPCODE_ADDI) == FMT_I, "addi uses I-type");
    ASSERT(INSN_FORMAT(OPCODE_LW) == FMT_I, "lw uses I-type");
    ASSERT(INSN_FORMAT(OPCODE_JALR) == INSN_FORMAT(OPCODE_ADDI), "jalr and addi share format");
    
    // BRANCH 和 STORE 都使用 FMT_SW
    ASSERT(INSN_FORMAT(OPCODE_BEQ) == FMT_SW, "beq uses SW-type");
    ASSERT(INSN_FORMAT(OPCODE_SW) == FMT_SW, "sw uses SW-type");
    ASSERT(INSN_FORMAT(OPCODE_BEQ) == INSN_FORMAT(OPCODE_SW), "beq and sw share format");
}

TEST(test_all_instructions) {
    // 测试所有指令已注册
    int count = 0;
    for (int i = 0; i < 256; i++) {
        if (INSN_VALID(i)) count++;
    }
    // 2026-10：原 39 + lb/lhu/lh/sh/srai/sra/sextb/sexth（lbu 是改名，不增） = 47
    // 2026-10-18：删 roli/rol（GROL 码回收给 SEXT8/SEXT16） = 45
    // 2026-10-18 晚些：加 andi/ori/xori（I 型逻辑立即数，复用 AND/OR/XOR）= 48
    ASSERT(count == 48, "all 48 instructions registered (not 是伪指令，不算 opcode)");
}

TEST(test_auipc) {
    // auipc 与 lui 编码逐位同形，但语义类型必须分开：
    // lui 的标签路径发 REL_HI20（绝对 + 0x800 补偿），auipc 是 PC 相对，
    // 复用会让每个符号偏 0x800。这条测试就是守住"别把两者并成一个"。
    ASSERT(OPCODE_AUIPC == 0x09, "AUIPC opcode");
    ASSERT(strcmp(INSN_NAME(OPCODE_AUIPC), "auipc") == 0, "auipc name");
    ASSERT(INSN_SEM(OPCODE_AUIPC) == INSN_SEM_AUIPC, "auipc semantics");
    ASSERT(INSN_SEM(OPCODE_AUIPC) != INSN_SEM_LUI, "auipc 不复用 lui 语义");
    ASSERT(INSN_FORMAT(OPCODE_AUIPC) == FMT_I, "auipc uses I-type");
    ASSERT(INSN_NUM_OPS(OPCODE_AUIPC) == 2, "auipc 2 operands");
    // 偏移不破坏既有枚举值（test_semantics_enum 钉死了 INSN_SEM_ZERO == 9）
    ASSERT(INSN_SEM_AUIPC > INSN_SEM_ZERO, "新语义类型只能往后加");
}

TEST(test_csr) {
    // CSR 家族的编码：opcode | rd[11:8] | rs1[15:12] | rs2[19:16] | off12[31:20]
    //   CSR 号 = R[rs2] + sext12(off12)，不是立即数 —— 这条测试钉住"号怎么进指令"
    //   以及"有符号 12 位偏移要按补码放"。
    ASSERT(OPCODE_CSRR  == 0x52, "csrr opcode");
    ASSERT(OPCODE_CSRRW == 0x53, "csrrw opcode");
    ASSERT(strcmp(INSN_NAME(OPCODE_CSRR),  "csrr")  == 0, "csrr name");
    ASSERT(strcmp(INSN_NAME(OPCODE_CSRRW), "csrrw") == 0, "csrrw name");
    ASSERT(INSN_SEM(OPCODE_CSRR)  == INSN_SEM_CSRR,  "csrr semantics");
    ASSERT(INSN_SEM(OPCODE_CSRRW) == INSN_SEM_CSRRW, "csrrw semantics");
    ASSERT(INSN_FORMAT(OPCODE_CSRR)  == FMT_CSR, "csrr uses FMT_CSR");
    ASSERT(INSN_FORMAT(OPCODE_CSRRW) == FMT_CSR, "csrrw uses FMT_CSR");
    ASSERT(INSN_NUM_OPS(OPCODE_CSRR)  == 3, "csrr 3 operands");
    ASSERT(INSN_NUM_OPS(OPCODE_CSRRW) == 4, "csrrw 4 operands");

    uint32_t w = 0;
    // csrr r3, r5, 0   -> 0x52 | rd=3<<8 | rs1=0 | rs2=5<<16 | off=0
    ASSERT(asm_encode("csrr", "r3, r5, 0", &w), "asm_encode csrr");
    ASSERT(w == 0x00050352u, "csrr r3, r5, 0 的编码");
    // csrrw r1, r2, r3, 0 -> 0x53 | rd=1<<8 | rs1=2<<12 | rs2=3<<16
    ASSERT(asm_encode("csrrw", "r1, r2, r3, 0", &w), "asm_encode csrrw");
    ASSERT(w == 0x00032153u, "csrrw r1, r2, r3, 0 的编码");
    // 负偏移必须按补码进 off12（"上一组"是合法用法，不能被截成 0）
    ASSERT(asm_encode("csrrw", "r1, r2, r0, -1", &w), "asm_encode csrrw 负数");
    ASSERT(w == 0xFFF02153u, "csrrw r1, r2, r0, -1 的编码");
    // r0 当基址 ⇒ CSR 号退化成纯立即数（asr 需要）
    ASSERT(asm_encode("csrr", "r1, r0, 5", &w), "asm_encode csrr 立即数号");
    ASSERT(w == 0x00500152u, "csrr r1, r0, 5 的编码");
}

// ========== 主函数 ==========

int main(void) {
    printf("=== 指令注册表单元测试（语义类型分离） ===\n\n");
    
    RUN_TEST(test_opcode_enum);
    RUN_TEST(test_semantics_enum);
    RUN_TEST(test_format_enum);
    RUN_TEST(test_sem_info_table);
    RUN_TEST(test_instruction_records);
    RUN_TEST(test_semantics_mapping);
    RUN_TEST(test_format_via_semantics);
    RUN_TEST(test_num_operands);
    RUN_TEST(test_opcode_valid);
    RUN_TEST(test_mnemonic_lookup);
    RUN_TEST(test_semantic_macros);
    RUN_TEST(test_format_reuse);
    RUN_TEST(test_all_instructions);
    RUN_TEST(test_auipc);
    RUN_TEST(test_csr);
    
    printf("\n=== 测试结果 ===\n");
    printf("通过：%d / %d\n", tests_passed, tests_run);
    if (tests_failed) printf("失败：%d\n", tests_failed);
    
    return (tests_failed == 0) ? 0 : 1;
}
