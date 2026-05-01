#ifndef PARSER_H
#define PARSER_H

#include "instruct_def.h"
#include <stdint.h>
#include <stdbool.h>

// 输出格式
typedef enum {
    FORMAT_BIN,   // 原始二进制
    FORMAT_HEX,   // Verilog $readmemh
} OutputFormat;

// 解析器 API
// 返回 0 成功，-1 失败
int parser_file(const char *input_path, const char *output_path, OutputFormat format);

#endif
