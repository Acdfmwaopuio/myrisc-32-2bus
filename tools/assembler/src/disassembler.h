#ifndef DISASSEMBLER_H
#define DISASSEMBLER_H

#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>

// 反汇编器选项
typedef struct {
    bool use_abi;   // true=输出 ABI 寄存器名，false=输出 rN
} DisasmOptions;

// 反汇编单个 32 位指令到输出流
// 返回写入的字符数
int disasm_instruction(FILE *out, uint32_t addr, uint32_t instr, const DisasmOptions *opts);

// 反汇编 hex 文件
// hex 格式见 output_hex(): @ADDR\n + 4 行小端字节
int disasm_hex_file(FILE *out, const char *input_path, const DisasmOptions *opts);

// 反汇编二进制文件（原始 32-bit 小端字，从地址 0 开始连续排列）
int disasm_bin_file(FILE *out, const char *input_path, const DisasmOptions *opts);

#endif // DISASSEMBLER_H
