# 汇编器预处理模块设计

## 背景

汇编器当前只支持单文件汇编，且不包含预处理阶段。

需要支持：

1.  **多源文件**：`#include "xxx.asm"`
2.  **符号宏**：`#define SYM value` 和 `#undef SYM`
3.  **条件编译**：`#ifdef` / `#ifndef` / `#else` / `#endif`
4.  **伪指令保留**：原有的 `shri`/`shr` 伪指令继续在 `lexer.c` 处理

预处理指令使用 `#` 前缀（类 C 风格），与芯片原有的 `.org` `.label` 指令区分。

## 架构

### 位置

预处理是纯文本阶段，插在"读文件"和"词法分析"之间：

```
读源文件 → 预处理 → 词法分析 → 符号收集(1-pass) → 代码生成(2-pass) → 输出
```

### 依赖关系

- 预处理模块 (`preprocessor.c/h`) **不依赖** lexer / parser
- 输入：源文件路径 + 源文本
- 输出：处理后的完整文本字符串（内联了所有 include，展开了宏，条件块已过滤）
- parser 看到的已经是"展开后"的文本，lexer 无感知

## 预处理指令

所有指令以 `#` 开头，行首第一个非空字符。`#` 后紧跟指令名，无空格。

### `#include "path"`

```
#include "macros.asm"
#include "../common/regs.asm"
```

- 只支持 `"..."` 双引号形式，不支持 `<>`
- 路径相对于当前源文件所在目录（非汇编器工作目录）
- 递归展开：被 include 的文件也可以有 `#include`
- 重复 include **不做去重**（与 C 不同，因为汇编没有 header guard 惯例）

### `#define name [value]`

```
#define IMM_TEST 5
#define DEBUG
```

- name 只能由字母、数字、下划线组成，首字符不能是数字
- value 可选，缺省为空（用于 `#ifdef` 标记）
- value 是字符串，在后面文本中直接替换。例如 `IMM_TEST` 出现在源码中 → 替换为 `5`

### `#undef name`

```
#undef DEBUG
```

- 删除已定义的宏

### `#ifdef name`

```
#ifdef DEBUG
    li r1, 0xFF
#endif
```

- 如果 name 已定义（即使是空值），包含后续行直到 `#endif` / `#else`

### `#ifndef name`

```
#ifndef RELEASE
    jmp debug_handler
#endif
```

- 如果 name 未定义，包含后续行

### `#else`

与 `#ifdef` / `#ifndef` 配对使用。

### `#endif`

结束条件块。必须与 `#ifdef` / `#ifndef` 配对。

### `#error "message"`

```
#ifndef VERSION
#error "VERSION not defined"
#endif
```

- 输出错误信息到 stderr，终止汇编

## 数据结构

### 宏表

最简单的数组实现：

```c
#define MAX_MACROS 512
#define MAX_MACRO_NAME_LEN 64
#define MAX_MACRO_VALUE_LEN 256

typedef struct {
    char name[MAX_MACRO_NAME_LEN];
    char value[MAX_MACRO_VALUE_LEN];
    bool defined;
} Macro;

typedef struct {
    Macro entries[MAX_MACROS];
    size_t count;
} MacroTable;
```

### 条件编译栈

`#ifdef` 可以嵌套，需要一个栈跟踪当前所在的条件块状态：

```c
#define MAX_COND_DEPTH 64

typedef enum {
    COND_ACTIVE,      // 当前块被包含
    COND_SKIPPING,    // 当前块被跳过（#ifdef 失败）
    COND_DONE,        // 已经遇到 #else，不在该条件块中
} CondState;

typedef struct {
    CondState stack[MAX_COND_DEPTH];
    size_t depth;
} CondStack;
```

## 处理流程

```
输入: source_path (char*), source_text (char*)

1. 按行拆解 source_text
2. 每行检查首非空字符是否为 '#'
   a) 是预处理指令 → 执行对应操作
      - #include: 递归读取文件，内联内容
      - #define: 加入宏表
      - #undef: 从宏表删除
      - #ifdef / #ifndef: 压入条件栈
      - #else: 切换条件栈顶状态
      - #endif: 弹出条件栈
      - #error: 报错终止
   b) 是普通行 → 进行宏替换后追加到输出
3. 如果条件栈未完全闭合 → 报错
4. 返回: output 字符串 + 错误信息
```

### 宏替换规则

- 只在普通行（非预处理指令行）中进行
- 使用 token 方式匹配：宏名作为完整单词出现时才替换
- 替换是纯文本的，不递归展开（宏值中若含另一个宏名，不做二次替换）

## 文件结构

```
tools/assembler/src/
├── preprocessor.h    ← 类型定义 + API 声明
├── preprocessor.c    ← 实现
├── parser.c          ← parser_file() 调用预处理
├── parser.h
├── instruct_def.h
├── instruct_def.c
├── lexer.c
└── lexer.h
```

### preprocessor.h 公共 API

```c
#ifndef PREPROCESSOR_H
#define PREPROCESSOR_H

#include <stdbool.h>
#include <stddef.h>

typedef struct {
    char *output;       // 预处理后的文本（调用者 free）
    bool has_error;
    char error_msg[512];
} PreprocessorResult;

// 执行预处理
// filepath: 源文件路径（用于解析 #include 的相对路径）
// src: 源文件内容（预处理后会更新）
// result: 输出结果
void preprocessor_run(const char *filepath, const char *src, PreprocessorResult *result);

#endif
```

## 不支持的（初版不实现）

- `#if` / `#elif`（条件表达式）：纯 `#ifdef` / `#ifndef` 足够初版需求
- `#line`
- `#pragma`
- 宏参数的类函数宏（如 `#define ADD(x,y) x+y`）
- 递归宏展开
- include guard 检测

## parser.c 改动

`parser_file()` 函数中，读文件后插入预处理调用：

```c
// 读文件
size_t read_size = fread(src, 1, size, in);
src[read_size] = '\0';
fclose(in);

// === 新增：预处理 ===
PreprocessorResult pp_result;
preprocessor_run(input_path, src, &pp_result);
free(src);
if (pp_result.has_error) {
    fprintf(stderr, "预处理错误: %s\n", pp_result.error_msg);
    free(pp_result.output);
    free(tokens);
    return -1;
}
src = pp_result.output;  // 用预处理后的文本替换原文本
// === 预处理结束 ===

// 原有 lexer/parser 流程不变
Lexer lex;
lexer_init(&lex, src);
```

## 编译集成

需要在 `Makefile` 中把 `preprocessor.c` 加入编译：

```makefile
SRC = lexer.c parser.c instruct_def.c preprocessor.c
```

如果使用现有 Makefile 的手写规则，需确认已包含。
