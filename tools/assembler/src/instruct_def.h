#ifndef INSTRUCT_DEF_H
#define INSTRUCT_DEF_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

// ========== 指令编码格式 ==========
// 决定二进制布局（用于编码/解码）
typedef enum {
    FMT_NONE = 0,
    FMT_R,      // rd rs1 rs2
    FMT_I,      // rd rs1 imm
    FMT_SW,     // rs1 rs2 imm
    FMT_CSR,    // csr 家族：rd / rs1? / rs2 / off12 —— 见 opcode 表
} InsnFormat;

// ========== 指令语义类型 ==========
// 决定指令的功能分类（用于解码逻辑复用）
typedef enum {
    INSN_SEM_NONE = 0,
    INSN_SEM_ALU_R,   // ALU R-type: add, cmp, and, or, shl, shr
    INSN_SEM_ALU_I,   // ALU I-type: addi, shli, shri
    INSN_SEM_LOAD,    // 加载：lw
    INSN_SEM_STORE,   // 存储：sw
    INSN_SEM_BRANCH,  // 条件分支：beq, bneq, bgt, blt
    INSN_SEM_JUMP,    // 跳转：jalr
    INSN_SEM_SPECIAL, // 特殊：not
    INSN_SEM_LUI,     // lui：rd imm（2 操作数）
    INSN_SEM_ZERO,    // 无操作数：iret
    // ⚠ 新语义类型**只能往后加**：test_instruct.c 把前面每个值都钉死了
    //   （INSN_SEM_ZERO == 9 等），插在中间会让那条单测直接挂。
    INSN_SEM_AUIPC,   // auipc：rd imm（2 操作数，PC 相对；编码与 lui 逐位同形）
    // CSR 家族（2026-10-10）。CSR 号不是立即数，而是 `R[rs2] + sext12(offset)`
    //   算出来的 —— 和 addi/lw/sw 同一套寻址，`rs2 = r0` 时退化成纯立即数。
    INSN_SEM_CSRR,    // csrr  rd, rs2, offset        （3 操作数）
    INSN_SEM_CSRRW,   // csrrw rd, rs1, rs2, offset   （4 操作数）
    INSN_SEM_COUNT,
} InsnSemantics;

// ========== 指令语义信息 ==========
// 连接语义类型和编码格式
typedef struct {
    const char *name;       // 语义类型名称（调试用）
    InsnFormat format;      // 使用的编码格式
    uint8_t num_operands;   // 操作数数量
} InsnSemInfo;

// ========== Opcode 枚举 ==========
typedef enum {
    OPCODE_NOP    = 0x00,  // 伪指令：汇编器识别用，实际编码为 addi r0,r0,0 (0x00000001)
    OPCODE_UNKNOWN = 0xFE,  // 未知指令（用于 lexer 表示未找到）
    OPCODE_ADDI = 0x01,
    OPCODE_SHLI = 0x02,
    // 0x03 原来是 roli（rotate left immediate）。2026-10-18 ALU 收回 4-bit
    // 操作码时删掉了 GROL 码，rol/roli 两条指令一并删除 —— 0x03 现在空着。
    OPCODE_SUBI = 0x04,
    OPCODE_LUI  = 0x05,
    
    // 乘除立即数 (I-type)
    OPCODE_MULIU = 0x06,
    OPCODE_DIVIU = 0x07,
    OPCODE_REMIU = 0x08,

    // PC 相对取址（编码与 lui 逐位同形：opcode | rd[11:8] | uimm20[31:12]）。
    // 语义 rd = CUR_PC + (uimm20<<12) —— 微码见 mcode_srcs/09-auipc。
    OPCODE_AUIPC = 0x09,

    // 逻辑立即数（2026-10-18 加）：rd = rs1 &/|/^ sximm16
    //   不需要新 ALU 操作码 —— 复用现成的 OP_AND/OP_OR/OP_XOR，
    //   第二操作数走 I 型的 sximm16 路径（微码 `i_exec`），所以每条
    //   只有一行微码（mcode_srcs/0A-andi 等）。
    //   ⚠ 立即数是 16 位**符号扩展**：andi 0xFF ✓，andi 0xFFFF 会变成 & -1。
    OPCODE_ANDI = 0x0A,
    OPCODE_ORI  = 0x0B,
    OPCODE_XORI = 0x0C,
    
    OPCODE_ADD  = 0x11,
    OPCODE_CMP  = 0x12,
    OPCODE_AND  = 0x13,
    OPCODE_OR   = 0x14,
    OPCODE_SHL  = 0x15,
    // 0x16 原来是 rol（rotate left register）。随 GROL 码一起删除（2026-10-18），
    // 现在空着；C 后端从来不会生成 rotate。
    OPCODE_SUB  = 0x17,
    
    OPCODE_XOR  = 0x18,
    OPCODE_SRA  = 0x1E,		// 算术右移（寄存器移位量，R-type）
    
    OPCODE_CMPU = 0x1A,
    
    // 乘除寄存器 (R-type)
    OPCODE_MULU = 0x1B,
    OPCODE_DIVU = 0x1C,
    OPCODE_REMU = 0x1D,
    
    // 0x1F：原 not 的"特殊槽"，现由 nor 占用。
    // `not rd, rs1` 是预处理器伪指令，展开为 `nor rd, rs1, r0`（见 preprocessor.c）。
    OPCODE_NOR  = 0x1F,
    
    OPCODE_JALR = 0x20,
    OPCODE_JAL  = 0x2F,
    
    OPCODE_BEQ  = 0x21,
    OPCODE_BNEQ = 0x22,
    OPCODE_BGT  = 0x23,
    OPCODE_BLT  = 0x24,
    OPCODE_BGE  = 0x25,
    OPCODE_BLE  = 0x26,
    
    // 加载家族（2026-10）：0x32 原来是零扩展的 lb，改名为 lbu（语义/编码
    // 不变，旧二进制兼容）；新的 lb 是有符号字节读，另占 0x33。
    OPCODE_LW   = 0x31,
    OPCODE_LBU  = 0x32,		// 字节零扩展（原 lb）
    OPCODE_LB   = 0x33,		// 字节符号扩展（新）
    OPCODE_LHU  = 0x34,		// 半字零扩展
    OPCODE_LH   = 0x35,		// 半字符号扩展
    
    OPCODE_SW   = 0x41,
    OPCODE_SB   = 0x42,
    OPCODE_SH   = 0x43,		// 半字写（低 16 位）

    // 独立符号扩展（2 操作数，rs2 固定 0；复用 INSN_SEM_SPECIAL 的 2-op 路径）
    OPCODE_SEXTB = 0x36,
    OPCODE_SEXTH = 0x37,

    // 算术右移立即数（QBE 的 sar 常数；ALU 的 OP_SRA）
    OPCODE_SRAI = 0x19,
    
    OPCODE_IRET = 0x50,
    // 0x52-0x53: CSR 家族。CSR 号 = R[rs2] + sext12(offset)，见 INSN_SEM_CSRR。
    OPCODE_CSRR  = 0x52,
    OPCODE_CSRRW = 0x53,
    
    OPCODE_COUNT
} Opcode;

// ========== 指令记录 ==========
typedef struct {
    const char *name;
    InsnSemantics sem;
} InsnRecord;

// ========== 全局表 ==========
extern const InsnSemInfo g_insn_sem[INSN_SEM_COUNT];
extern const InsnRecord g_insn_records[256];

// ========== 指令格式联合体 ==========
typedef union {
    struct {
        uint8_t opcode;
        uint8_t rdr : 4;
        uint8_t rs1 : 4;
        uint8_t rs2 : 4;
        uint16_t rsv : 12;
    } fields;
    uint32_t u32;
} instr_r_t;

typedef union {
    struct {
        uint8_t opcode;
        uint8_t rdr : 4;
        uint8_t rs1 : 4;
        uint16_t simm;
    } fields;
    uint32_t u32;
} instr_i_t;

typedef union {
    struct {
        uint8_t opcode;
        uint8_t simm_hi4b : 4;
        uint8_t rs1 : 4;
        uint8_t rs2 : 4;
        uint16_t simm_lo12b : 12;
    } fields;
    uint32_t u32;
} instr_sw_t;

typedef union {
    struct {
        uint8_t opcode;
        uint8_t rdr : 4;
        uint32_t uimm20 : 20;
    } fields;
    uint32_t u32;
} instr_lui_t;

// CSR 家族：opcode | rd[11:8] | rs1[15:12] | rs2[19:16] | off12[31:20]
//   csrr  不用 rs1 槽（恒 0）
//   ⚠ off12 是**有符号** 12 位。CSR 号 = R[rs2] + sext12(off12)。
typedef union {
    struct {
        uint8_t opcode;
        uint8_t rdr : 4;
        uint8_t rs1 : 4;
        uint8_t rs2 : 4;
        uint32_t off12 : 12;
    } fields;
    uint32_t u32;
} instr_csr_t;

// ========== 便捷宏 ==========
#define INSN_NAME(op)       (g_insn_records[op].name)
#define INSN_SEM(op)        (g_insn_records[op].sem)
#define INSN_FORMAT(op)     (g_insn_sem[INSN_SEM(op)].format)
#define INSN_NUM_OPS(op)    (g_insn_sem[INSN_SEM(op)].num_operands)
#define INSN_VALID(op)      (g_insn_records[op].name != NULL)

// ========== 语义类型判断宏 ==========
#define INSN_IS_ALU(op)     (INSN_SEM(op) == INSN_SEM_ALU_R || INSN_SEM(op) == INSN_SEM_ALU_I)
#define INSN_IS_BRANCH(op)  (INSN_SEM(op) == INSN_SEM_BRANCH)
#define INSN_IS_JUMP(op)    (INSN_SEM(op) == INSN_SEM_JUMP)
#define INSN_IS_LOAD(op)    (INSN_SEM(op) == INSN_SEM_LOAD)
#define INSN_IS_STORE(op)   (INSN_SEM(op) == INSN_SEM_STORE)



// ========== 查找 API ==========

static inline uint8_t mnemonic_to_opcode(const char *name) {
    for (int i = 0; i < 256; i++) {
        if (g_insn_records[i].name && 
            __builtin_strcmp(g_insn_records[i].name, name) == 0) {
            return (uint8_t)i;
        }
    }
    return 0;
}

static inline bool opcode_is_valid(uint8_t opcode) {
    return g_insn_records[opcode].name != NULL;
}

static inline const char* opcode_to_mnemonic(uint8_t opcode) {
    const char *m = g_insn_records[opcode].name;
    return m ? m : "unknown";
}

static inline InsnFormat opcode_to_format(uint8_t opcode) {
    return g_insn_sem[g_insn_records[opcode].sem].format;
}

static inline uint8_t opcode_to_num_operands(uint8_t opcode) {
    return g_insn_sem[g_insn_records[opcode].sem].num_operands;
}

#endif // INSTRUCT_DEF_H
