#ifndef PREPROCESSOR_H
#define PREPROCESSOR_H

#include <stdbool.h>
#include <stddef.h>

#define PP_MAX_MACROS  512
#define PP_MAX_NAME    64
#define PP_MAX_VALUE   256
#define PP_MAX_DEPTH   64
#define PP_MAX_INCLUDE 32   // 最大 include 嵌套深度
#define PP_MAX_LINE    4096 // 单行最大长度

typedef struct {
    char name[PP_MAX_NAME];
    char value[PP_MAX_VALUE];
    bool defined;
} PpMacro;

typedef struct {
    PpMacro entries[PP_MAX_MACROS];
    size_t count;
} PpMacroTable;

typedef enum {
    COND_ACTIVE,
    COND_SKIPPING,
    COND_DONE,
} PpCondState;

typedef struct {
    PpCondState stack[PP_MAX_DEPTH];
    size_t depth;
} PpCondStack;

typedef struct {
    char *output;          // 预处理后的文本（调用者 free）
    bool has_error;
    char error_msg[1024];
} PreprocessorResult;

void preprocessor_run(const char *filepath, const char *src, PreprocessorResult *result);

#endif
