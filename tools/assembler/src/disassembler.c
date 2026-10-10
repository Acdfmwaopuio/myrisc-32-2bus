#include "disassembler.h"
#include "instruct_def.h"
#include "abi_regs.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

// ========== ABI 寄存器名反向查找 ==========

static const char *reg_to_abi(int reg_num) {
    static const char *tbl[] = {
        "zero", "ra", "sp", "gp", "tp",
        "a0", "a1", "a2", "a3",
        "s0", "s1", "s2", "s3",
        "t0", "t1", "t2",
    };
    if (reg_num >= 0 && reg_num < 16) return tbl[reg_num];
    return NULL;
}

// ========== 解码并输出一条指令 ==========

int disasm_instruction(FILE *out, uint32_t addr, uint32_t instr, const DisasmOptions *opts) {
    uint8_t opcode = (uint8_t)(instr & 0xFF);
    
    /* Detect nop pseudo-instruction: addi zero, zero, 0 = 0x00000001 */
    if (instr == 0x00000001) {
        return fprintf(out, "    // @%08X\n    nop\n", (unsigned)addr);
    }
    /* All-zero instruction (0x00000000) hangs the CPU (opcode 0 is instruct fetch) or just a 32'h0 data */
    if (instr == 0x00000000) {
        return fprintf(out, "    // @%08X\n    .word 0x00000000  // opcode 0 (or just data 0x0)\n", (unsigned)addr);
    }
    
    const char *mnemonic = opcode_to_mnemonic(opcode);
    
    if (!mnemonic || strcmp(mnemonic, "unknown") == 0) {
        return fprintf(out, "    .word 0x%08X       // unknown opcode 0x%02X\n",
                       (unsigned)instr, opcode);
    }
    
    InsnFormat fmt = opcode_to_format(opcode);
    InsnSemantics sem = INSN_SEM(opcode);
    int written = 0;
    
    // 输出地址注释
    written += fprintf(out, "    // @%08X\n", (unsigned)addr);
    
    // shri 伪指令检测（方向位 bit21 = simm[5]）
    if (opcode == OPCODE_SHLI && (instr & 0x00200000)) {
        instr_i_t dec;
        dec.u32 = instr;
        int rd = dec.fields.rdr;
        int rs1 = dec.fields.rs1;
        int imm = (int16_t)dec.fields.simm & 0x1F;
        const char *rd_s = opts->use_abi ? reg_to_abi(rd) : NULL;
        const char *rs1_s = opts->use_abi ? reg_to_abi(rs1) : NULL;
        if (rd_s && rs1_s) {
            written += fprintf(out, "    shri %s, %s, %d\n", rd_s, rs1_s, imm);
        } else {
            written += fprintf(out, "    shri r%d, r%d, %d\n", rd, rs1, imm);
        }
        return written;
    }
    
    switch (fmt) {
        case FMT_NONE: {
            written += fprintf(out, "    %s\n", mnemonic);
            break;
        }
        
        case FMT_R: {
            instr_r_t dec;
            dec.u32 = instr;
            int rd = dec.fields.rdr;
            int rs1 = dec.fields.rs1;
            int rs2 = dec.fields.rs2;
            
            if (sem == INSN_SEM_SPECIAL) {
                const char *rd_s = opts->use_abi ? reg_to_abi(rd) : NULL;
                const char *rs1_s = opts->use_abi ? reg_to_abi(rs1) : NULL;
                if (rd_s && rs1_s) {
                    written += fprintf(out, "    %s %s, %s\n", mnemonic, rd_s, rs1_s);
                } else {
                    written += fprintf(out, "    %s r%d, r%d\n", mnemonic, rd, rs1);
                }
            } else {
                const char *rd_s = opts->use_abi ? reg_to_abi(rd) : NULL;
                const char *rs1_s = opts->use_abi ? reg_to_abi(rs1) : NULL;
                const char *rs2_s = opts->use_abi ? reg_to_abi(rs2) : NULL;
                if (rd_s && rs1_s && rs2_s) {
                    written += fprintf(out, "    %s %s, %s, %s\n", mnemonic, rd_s, rs1_s, rs2_s);
                } else {
                    written += fprintf(out, "    %s r%d, r%d, r%d\n", mnemonic, rd, rs1, rs2);
                }
            }
            break;
        }
        
        case FMT_I: {
            /* LUI 与 AUIPC 编码逐位同形（rd[11:8] | uimm20[31:12]），
               只是 mnemonic 不同 —— 都在 g_insn_records 里按 opcode 取，
               所以这里共用一支。auipc 多打印一下它算出来的地址更直观。 */
            if (sem == INSN_SEM_LUI || sem == INSN_SEM_AUIPC) {
                instr_lui_t dec;
                dec.u32 = instr;
                int rd = dec.fields.rdr;
                uint32_t uimm20 = dec.fields.uimm20;
                const char *rd_s = opts->use_abi ? reg_to_abi(rd) : NULL;
                if (rd_s) {
                    written += fprintf(out, "    %s %s, 0x%05X\n", mnemonic, rd_s, (unsigned)uimm20);
                } else {
                    written += fprintf(out, "    %s r%d, 0x%05X\n", mnemonic, rd, (unsigned)uimm20);
                }
                if (sem == INSN_SEM_AUIPC) {
                    /* rd = 本条指令地址 + (uimm20<<12)（32 位回绕）。
                       ⚠ 这个值是相对**本反汇编器认的基址**（就是上面那行
                       `// @...`）算的。文件里不带地址信息时（裸 .bin）基址按 0
                       算，所以别把它当绝对地址读 —— 要看的是"本条地址 + 偏移"
                       这个关系，以及紧随其后那条 addi 补的低 12 位。 */
                    uint32_t off = uimm20 << 12;
                    uint32_t tgt = (uint32_t)addr + off;
                    written += fprintf(out, "    ; rd = 0x%08X = 本条地址 + 0x%X\n",
                                       (unsigned)tgt, (unsigned)off);
                }
            } else if (sem == INSN_SEM_JUMP) {
                /* JAL/JALR: show target address (PC + offset) */
                instr_i_t dec;
                dec.u32 = instr;
                int rd = dec.fields.rdr;
                int rs1 = dec.fields.rs1;
                int32_t offset = (int16_t)dec.fields.simm;
                uint32_t target = (uint32_t)((int32_t)addr + offset);
                
                const char *rd_s = opts->use_abi ? reg_to_abi(rd) : NULL;
                const char *rs1_s = opts->use_abi ? reg_to_abi(rs1) : NULL;
                
                if (rd_s && rs1_s) {
                    written += fprintf(out, "    %s %s, %s, %d\t// -> @%04X\n",
                                       mnemonic, rd_s, rs1_s, offset, (unsigned)target);
                } else {
                    written += fprintf(out, "    %s r%d, r%d, %d\t// -> @%04X\n",
                                       mnemonic, rd, rs1, offset, (unsigned)target);
                }
            } else if (sem == INSN_SEM_LOAD) {
                /* load: 打印成 RISC-V 风格 lw rd, imm(rs1) */
                instr_i_t dec;
                dec.u32 = instr;
                int rd = dec.fields.rdr;
                int rs1 = dec.fields.rs1;
                int16_t imm = (int16_t)dec.fields.simm;

                const char *rd_s = opts->use_abi ? reg_to_abi(rd) : NULL;
                const char *rs1_s = opts->use_abi ? reg_to_abi(rs1) : NULL;

                if (rd_s && rs1_s) {
                    written += fprintf(out, "    %s %s, %d(%s)\n", mnemonic, rd_s, imm, rs1_s);
                } else {
                    written += fprintf(out, "    %s r%d, %d(r%d)\n", mnemonic, rd, imm, rs1);
                }
            } else {
                instr_i_t dec;
                dec.u32 = instr;
                int rd = dec.fields.rdr;
                int rs1 = dec.fields.rs1;
                int16_t imm = (int16_t)dec.fields.simm;
                
                const char *rd_s = opts->use_abi ? reg_to_abi(rd) : NULL;
                const char *rs1_s = opts->use_abi ? reg_to_abi(rs1) : NULL;
                
                if (rd_s && rs1_s) {
                    written += fprintf(out, "    %s %s, %s, %d\n", mnemonic, rd_s, rs1_s, imm);
                } else {
                    written += fprintf(out, "    %s r%d, r%d, %d\n", mnemonic, rd, rs1, imm);
                }
            }
            break;
        }
        
        case FMT_SW: {
            instr_sw_t dec;
            dec.u32 = instr;
            int rs1 = dec.fields.rs1;
            int rs2 = dec.fields.rs2;
            int16_t imm = (int16_t)((dec.fields.simm_hi4b << 12) | dec.fields.simm_lo12b);
            
            const char *rs1_s = opts->use_abi ? reg_to_abi(rs1) : NULL;
            const char *rs2_s = opts->use_abi ? reg_to_abi(rs2) : NULL;
            
            if (sem == INSN_SEM_STORE) {
                /* store: 打印成 RISC-V 风格 sw rs2, imm(rs1) */
                if (rs1_s && rs2_s) {
                    written += fprintf(out, "    %s %s, %d(%s)\n", mnemonic, rs2_s, imm, rs1_s);
                } else {
                    written += fprintf(out, "    %s r%d, %d(r%d)\n", mnemonic, rs2, imm, rs1);
                }
            } else {
                if (rs1_s && rs2_s) {
                    written += fprintf(out, "    %s %s, %s, %d\n", mnemonic, rs1_s, rs2_s, imm);
                } else {
                    written += fprintf(out, "    %s r%d, r%d, %d\n", mnemonic, rs1, rs2, imm);
                }
            }
            break;
        }

        case FMT_CSR: {
            /* CSR 家族：CSR 号 = R[rs2] + sext12(off12)。
               反汇编只能把两边都摆出来 —— 号是运行时算的，静态算不出具体是哪个。
               rs1 槽在 csrr 里恒 0，所以按语义决定打几个操作数。 */
            instr_csr_t dec;
            dec.u32 = instr;
            int rd  = dec.fields.rdr;
            int rs1 = dec.fields.rs1;
            int rs2 = dec.fields.rs2;
            int16_t off = (int16_t)(dec.fields.off12 << 4) >> 4;   /* 有符号 12 位 */

            const char *rd_s  = opts->use_abi ? reg_to_abi(rd)  : NULL;
            const char *rs1_s = opts->use_abi ? reg_to_abi(rs1) : NULL;
            const char *rs2_s = opts->use_abi ? reg_to_abi(rs2) : NULL;

            if (sem == INSN_SEM_CSRRW && rs1_s && rs2_s && rd_s) {
                written += fprintf(out, "    %s %s, %s, %s, %d\n",
                                   mnemonic, rd_s, rs1_s, rs2_s, off);
            } else if (sem == INSN_SEM_CSRRW) {
                written += fprintf(out, "    %s r%d, r%d, r%d, %d\n",
                                   mnemonic, rd, rs1, rs2, off);
            } else if (rd_s && rs2_s) {
                written += fprintf(out, "    %s %s, %s, %d\n", mnemonic, rd_s, rs2_s, off);
            } else {
                written += fprintf(out, "    %s r%d, r%d, %d\n", mnemonic, rd, rs2, off);
            }
            break;
        }
    }
    
    return written;
}

// 从一行中提取十六进制数据
// 返回读取的字节数（0/1/4），bytes 输出
// 支持两种格式:
//   - 单字节: "FF"
//   - 32位字: "0122F0FF" (8 hex chars, 内存顺序 = 小端序)
static int parse_hex_line(const char *line, uint8_t *bytes_out) {
    while (*line && isspace((unsigned char)*line)) line++;
    if (!*line || *line == '/' || *line == '#') return 0;
    
    // 收集所有 hex 字符，忽略中间的空白
    char hex_buf[32];
    int hex_idx = 0;
    const char *p = line;
    while (*p) {
        if (isxdigit((unsigned char)*p)) {
            if (hex_idx < 31) hex_buf[hex_idx++] = *p;
        } else if (*p == '/' || *p == '#') {
            break;
        }
        p++;
    }
    hex_buf[hex_idx] = '\0';
    
    if (hex_idx == 0) return 0;
    
    if (hex_idx >= 8) {
        // 8-hex-char word format: "0122F0FF"
        // Parse as 4 bytes in memory order (LSB first = TCC format)
        char tmp[3] = {0};
        for (int i = 0; i < 4 && i * 2 + 1 < hex_idx; i++) {
            tmp[0] = hex_buf[i * 2];
            tmp[1] = hex_buf[i * 2 + 1];
            bytes_out[i] = (uint8_t)strtoul(tmp, NULL, 16);
        }
        return 4;
    } else if (hex_idx >= 2) {
        // 2-hex-char byte: "FF"
        bytes_out[0] = (uint8_t)strtoul(hex_buf, NULL, 16);
        return 1;
    } else {
        // 1 hex char: "F"
        bytes_out[0] = (uint8_t)strtoul(hex_buf, NULL, 16);
        return 1;
    }
}

// ========== Hex 文件反汇编 ==========

int disasm_hex_file(FILE *out, const char *input_path, const DisasmOptions *opts) {
    FILE *in = fopen(input_path, "r");
    if (!in) {
        fprintf(stderr, "错误：无法打开输入文件 '%s'\n", input_path);
        return -1;
    }
    
    fprintf(out, "// Disassembly of %s\n", input_path);
    fprintf(out, "\n");
    
    char line[512];
    uint32_t current_addr = 0;
    uint8_t bytes[4];
    int byte_count = 0;
    int insn_count = 0;
    // 跟踪当前行的格式，确保不混用
    int format_width = 0;  // 0=未定, 1=单字节格式, 4=32位字格式
    
    while (fgets(line, sizeof(line), in)) {
        // 去掉换行符
        size_t len = strlen(line);
        while (len > 0 && (line[len-1] == '\n' || line[len-1] == '\r'))
            line[--len] = '\0';
        
        // 跳过空行和注释
        if (len == 0 || line[0] == '/' || line[0] == '#') continue;
        
        // 地址行: @XXXXXXXX
        if (line[0] == '@') {
            // 刷新未完成的指令
            if (byte_count > 0) {
                if (byte_count == 4) {
                    uint32_t instr = ((uint32_t)bytes[0]) |
                                     ((uint32_t)bytes[1] << 8) |
                                     ((uint32_t)bytes[2] << 16) |
                                     ((uint32_t)bytes[3] << 24);
                    disasm_instruction(out, current_addr, instr, opts);
                    insn_count++;
                } else {
                    fprintf(stderr, "警告：地址 @%s 处有不完整的指令（%d 字节）\n",
                            line + 1, byte_count);
                }
                byte_count = 0;
            }
            
            // 解析新地址
            current_addr = (uint32_t)strtoul(line + 1, NULL, 16);
            continue;
        }
        
        // 数据行
        int n = parse_hex_line(line, bytes + byte_count);
        if (n == 0) continue;  // 注释或空行（已跳过）
        
        // 确定格式宽度
        if (format_width == 0) format_width = n;
        
        if (format_width == 4 && n == 4) {
            // 32位字格式：一行一条指令
            uint32_t instr = ((uint32_t)bytes[0]) |
                             ((uint32_t)bytes[1] << 8) |
                             ((uint32_t)bytes[2] << 16) |
                             ((uint32_t)bytes[3] << 24);
            disasm_instruction(out, current_addr, instr, opts);
            current_addr += 4;
            byte_count = 0;
            insn_count++;
        } else if (format_width == 1 && n == 1) {
            // 单字节格式：逐字节拼凑
            byte_count += 1;
            if (byte_count == 4) {
                uint32_t instr = ((uint32_t)bytes[0]) |
                                 ((uint32_t)bytes[1] << 8) |
                                 ((uint32_t)bytes[2] << 16) |
                                 ((uint32_t)bytes[3] << 24);
                disasm_instruction(out, current_addr, instr, opts);
                current_addr += 4;
                byte_count = 0;
                insn_count++;
            }
        } else {
            // 格式不匹配或未知格式
            fprintf(stderr, "警告：格式宽度不一致（预期%d，实际%d），地址 @%08X\n",
                    format_width, n, (unsigned)current_addr);
        }
    }
    
    // 最后未完成的指令
    if (byte_count > 0) {
        fprintf(stderr, "警告：文件末尾有不完整的指令（%d 字节，地址 @%08X）\n",
                byte_count, (unsigned)current_addr);
    }
    
    fclose(in);
    fprintf(out, "\n// %d 条指令\n", insn_count);
    return insn_count;
}

// ========== 二进制文件反汇编 ==========

int disasm_bin_file(FILE *out, const char *input_path, const DisasmOptions *opts) {
    FILE *in = fopen(input_path, "rb");
    if (!in) {
        fprintf(stderr, "错误：无法打开输入文件 '%s'\n", input_path);
        return -1;
    }
    
    fprintf(out, "// Disassembly of %s\n", input_path);
    fprintf(out, "\n");
    
    fseek(in, 0, SEEK_END);
    long file_size = ftell(in);
    fseek(in, 0, SEEK_SET);
    
    int word_count = file_size / 4;
    int insn_count = 0;
    
    for (int i = 0; i < word_count; i++) {
        uint32_t instr = 0;
        if (fread(&instr, 4, 1, in) != 1) break;
        
        uint32_t addr = (uint32_t)(i * 4);
        disasm_instruction(out, addr, instr, opts);
        insn_count++;
    }
    
    fclose(in);
    fprintf(out, "\n// %d 条指令\n", insn_count);
    return insn_count;
}
