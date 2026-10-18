#include "instruct_def.h"

// ========== 指令语义信息表 ==========
// 索引 = InsnSemantics 枚举值
// 每个语义类型指定：名称、编码格式、操作数数量
// 多个语义类型可复用同一编码格式
const InsnSemInfo g_insn_sem[INSN_SEM_COUNT] = {
    [INSN_SEM_NONE]   = { "none",   FMT_NONE, 0 },  // 无效类型
    
    // ALU 指令
    [INSN_SEM_ALU_R]  = { "alu_r",  FMT_R,    3 },  // R-type ALU: add, cmp, and, or, shl
    [INSN_SEM_ALU_I]  = { "alu_i",  FMT_I,    3 },  // I-type ALU: addi, shli, subi
    
    // 访存指令
    [INSN_SEM_LOAD]   = { "load",   FMT_I,    3 },  // 加载：lw (复用 I-type 格式)
    [INSN_SEM_STORE]  = { "store",  FMT_SW,   3 },  // 存储：sw (复用 SW-type 格式)
    
    // 控制流指令
    [INSN_SEM_BRANCH] = { "branch", FMT_SW,   3 },  // 条件分支：beq, bneq, bgt, blt (复用 SW-type 格式)
    [INSN_SEM_JUMP]   = { "jump",   FMT_I,    3 },  // 跳转：jalr (复用 I-type 格式)
    
    // 特殊指令
    [INSN_SEM_SPECIAL]= { "special",FMT_R,    2 },  // 特殊：not (R-type 变体，单操作数)
    [INSN_SEM_ZERO]   = { "zero",   FMT_NONE, 0 },  // 无操作数：iret
    
    // LUI：rd, imm（2 操作数，I-type 编码格式）
    // CSR 家族：3 / 4 操作数，专用 FMT_CSR
    [INSN_SEM_CSRR]   = { "csrr",   FMT_CSR,  3 },
    [INSN_SEM_CSRRW]  = { "csrrw",  FMT_CSR,  4 },

    [INSN_SEM_LUI]    = { "lui",    FMT_I,    2 },

    // AUIPC：rd, imm（2 操作数）。编码格式和 lui 逐位一样，但语义是 PC 相对，
    // 所以**不复用 INSN_SEM_LUI** —— 理由见 parser.c 的 handle_sem_auipc。
    [INSN_SEM_AUIPC]  = { "auipc",  FMT_I,    2 },
};

// ========== 指令记录表 ==========
// 索引 = Opcode 枚举值
// 语义类型决定指令的功能分类，编码格式决定二进制布局
// 多个 opcode 可共享同一语义类型（复用解码逻辑）
const InsnRecord g_insn_records[256] = {
    // Pseudo-instruction: nop maps to addi r0,r0,0 (0x00000001)
    [0x00] = { "nop", INSN_SEM_ZERO },
    
    // 0xFE: 未知指令（用于 lexer 表示未找到）
    [OPCODE_UNKNOWN] = { "unknown", INSN_SEM_NONE },
    
    // 0xFF: 保留
    
    // 0x01-0x02/0x04-0x08: ALU I-type 立即数指令
    //   （0x03 原来是 roli，2026-10-18 随 GROL 码一起删除）
    [OPCODE_ADDI] = { "addi", INSN_SEM_ALU_I },
    [OPCODE_SHLI] = { "shli", INSN_SEM_ALU_I },
    [OPCODE_SUBI]  = { "subi",  INSN_SEM_ALU_I },
    [OPCODE_MULIU] = { "muliu", INSN_SEM_ALU_I },
    [OPCODE_DIVIU] = { "diviu", INSN_SEM_ALU_I },
    [OPCODE_REMIU] = { "remiu", INSN_SEM_ALU_I },

    // 0x09: AUIPC — PC 相对取址（编码与 lui 同形：rd[11:8] | uimm20[31:12]）
    [OPCODE_AUIPC] = { "auipc", INSN_SEM_AUIPC },

    // 0x0A-0x0C: 逻辑立即数。复用 ALU 的 AND/OR/XOR + I 型 sximm16 操作数，
    //   微码各一行（0A-andi / 0B-ori / 0C-xori），不需要新 ALU 操作码。
    [OPCODE_ANDI] = { "andi", INSN_SEM_ALU_I },
    [OPCODE_ORI]  = { "ori",  INSN_SEM_ALU_I },
    [OPCODE_XORI] = { "xori", INSN_SEM_ALU_I },
    
    // 0x11-0x15/0x17-0x18: ALU R-type 算术逻辑指令
    //   （0x16 原来是 rol，2026-10-18 随 GROL 码一起删除）
    [OPCODE_ADD]  = { "add",  INSN_SEM_ALU_R },
    [OPCODE_CMP]  = { "cmp",  INSN_SEM_ALU_R },
    [OPCODE_AND]  = { "and",  INSN_SEM_ALU_R },
    [OPCODE_OR]   = { "or",   INSN_SEM_ALU_R },
    [OPCODE_SHL]  = { "shl",  INSN_SEM_ALU_R },
    [OPCODE_SUB]  = { "sub",  INSN_SEM_ALU_R },
    [OPCODE_XOR]  = { "xor",  INSN_SEM_ALU_R },
    // 0x1E: 算术右移（寄存器移位量；常数走 0x19 的 srai）
    [OPCODE_SRA]  = { "sra",  INSN_SEM_ALU_R },
    [OPCODE_CMPU]= { "cmpu", INSN_SEM_ALU_R },
    [OPCODE_MULU]= { "mulu", INSN_SEM_ALU_R },
    [OPCODE_DIVU]= { "divu", INSN_SEM_ALU_R },
    [OPCODE_REMU]= { "remu", INSN_SEM_ALU_R },
    
    // 0x1F: nor（ALU R-type）。`not` 是预处理器伪指令，展开为 nor rd, rs1, r0
    [OPCODE_NOR]  = { "nor",  INSN_SEM_ALU_R },
    
    [OPCODE_JAL]  = { "jal",  INSN_SEM_JUMP },

    // 0x20-0x2F: 跳转指令（复用 I-type 格式）
    [OPCODE_JALR] = { "jalr", INSN_SEM_JUMP },

    // 0x21-0x26: 条件分支指令（复用 SW-type 格式）
    [OPCODE_BEQ]  = { "beq",  INSN_SEM_BRANCH },
    [OPCODE_BNEQ] = { "bneq", INSN_SEM_BRANCH },
    [OPCODE_BGT]  = { "bgt",  INSN_SEM_BRANCH },
    [OPCODE_BLT]  = { "blt",  INSN_SEM_BRANCH },
    [OPCODE_BGE]  = { "bge",  INSN_SEM_BRANCH },
    [OPCODE_BLE]  = { "ble",  INSN_SEM_BRANCH },
    
    // 0x31-0x35: 加载指令（复用 I-type 格式）
    //   0x32 原语义就是零扩展，改名 lbu 以免和新的有符号 lb 混淆。
    [OPCODE_LW]   = { "lw",   INSN_SEM_LOAD },
    [OPCODE_LBU]  = { "lbu",  INSN_SEM_LOAD },
    [OPCODE_LB]   = { "lb",   INSN_SEM_LOAD },
    [OPCODE_LHU]  = { "lhu",  INSN_SEM_LOAD },
    [OPCODE_LH]   = { "lh",   INSN_SEM_LOAD },
    
    // 0x41-0x43: 存储指令（复用 SW-type 格式）
    [OPCODE_SW]   = { "sw",   INSN_SEM_STORE },
    [OPCODE_SB]   = { "sb",   INSN_SEM_STORE },
    [OPCODE_SH]   = { "sh",   INSN_SEM_STORE },

    // 0x19: 算术右移立即数（I-type；移位量取低 5 位）
    [OPCODE_SRAI] = { "srai", INSN_SEM_ALU_I },

    // 0x36/0x37: 独立符号扩展（2 操作数 rd, rs1；rs2 固定 0）
    [OPCODE_SEXTB] = { "sextb", INSN_SEM_SPECIAL },
    [OPCODE_SEXTH] = { "sexth", INSN_SEM_SPECIAL },
    
    // 0x50: 特殊指令
    [OPCODE_IRET] = { "iret", INSN_SEM_ZERO },

    // 0x52-0x53: CSR 家族。rtl 侧见 rtl-design/cpu_2bus_ver.v 的「CSR 文件」、
    //   mcode_srcs/52-csrr 与 53-csrrw。
    [OPCODE_CSRR]  = { "csrr",  INSN_SEM_CSRR },
    [OPCODE_CSRRW] = { "csrrw", INSN_SEM_CSRRW },
    
    // 0x05: LUI — 装载高20位立即数
    [OPCODE_LUI]  = { "lui",  INSN_SEM_LUI },
    
    // 其余 opcode 默认为 {NULL, INSN_SEM_NONE}，表示未定义
};
