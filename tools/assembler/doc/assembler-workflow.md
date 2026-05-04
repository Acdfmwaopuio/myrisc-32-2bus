# 汇编器工作流

## 流水线

```
 源文件(.asm)
      │
      ▼
 ① PP 预处理
    ─ #include 内联
    ─ #define / #undef 宏替换
    ─ #ifdef / #else / #endif 条件编译
    ─ #error 检错
      │
      ▼  (展开后的纯文本)
 ② LEX 词法分析
    ─ 拆解为 Token 流
    ─ 指令助记符 → Opcode 枚举
    ─ 伪指令别名 (shri→SHLI, shr→SHL)
    ─ 立即数解析（0x, 0b, 十进制）
      │
      ▼  (Token[])
 ③ PARSE 语法分析
    ├── pass1: 符号收集
    │   ─ 扫描标签 (.label / label:)
    │   ─ 计算当前地址 (pc)
    │   ─ 填充符号表
    │
    └── pass2: 代码生成
        ─ 查符号表解析地址引用
        ─ 指令编码 (encode_i/r/sw_type)
        ─ 生成 32-bit 机器码序列
          │
          ▼  (uint32_t[], addr[])
 ④ OUTPUT 输出
    ├── hex: Verilog $readmemh 格式
    └── bin: 原始二进制
```

## 数据流

| 阶段 | 输入 | 处理 | 输出 |
|------|------|------|------|
| PP | 源文件路径 + 源文本 (char*) | 类 C 文本预处理 | 展开后的文本 (char*) |
| LEX | 文本 (char*) | 词法拆解 + 指令查找 | Token[] |
| PARSE-1 | Token[] | 扫描标签，计算地址 | 符号表 |
| PARSE-2 | Token[] + 符号表 | 操作数解析 + 编码插值 | uint32_t[], addr[] |
| OUTPUT | 机器码 + 地址 + 符号表 | 格式输出 | .hex / .bin 文件 |

## 模块边界

```
preprocessor.c/h     ← 纯文本操作，不依赖其他模块
    ↓ (展开后文本)
lexer.c/h            ← 依赖 instruct_def.h（指令查找表）
    ↓ (Token[])
parser.c/h           ← 依赖 lexer.h + instruct_def.h
    ↓ (uint32_t[])
main/调用方           ← 选择输出格式，写文件
```

## 调用方视角

`assembler_workflow()`（如果存在一个统一的入口函数）：

```c
int assembler_workflow(const char *input_path, const char *output_path, OutputFormat fmt) {
    // 1. 读源文件
    char *src = read_file(input_path);
    if (!src) return -1;
    
    // 2. 预处理
    PreprocessorResult pp;
    preprocessor_run(input_path, src, &pp);
    free(src);
    if (pp.has_error) { free(pp.output); return -1; }
    src = pp.output;
    
    // 3. 词法分析
    Lexer lex;
    lexer_init(&lex, src);
    Token tokens[8192];
    size_t token_count = 0;
    // ... lexer loop ...
    
    // 4. 两趟解析
    SymbolTable symtab;
    ParserState ps;
    // pass1: 符号收集
    // pass2: 代码生成
    
    // 5. 输出
    output_hex(output_path, code, addrs, code_count);
    
    free(src);
    return 0;
}
```

实际上当前入口是 `parser_file()`，改造后它内部会：

```
parser_file()
  ├─ 读文件
  ├─ preprocessor_run()   ← 新增
  ├─ lexer_init()         ← 原有的
  ├─ pass1_collect_symbols()
  ├─ pass2_generate_code()
  ├─ output_hex/bin()
  └─ 返回
```

## 错误传递

```
PP 阶段错误 → 终止，不送 LEX
LEX 阶段错误（非法词法）→ parser 报错 + 终止
PARSE 阶段错误（语法/符号未定义）→ 报错 + 终止
OUTPUT 阶段错误（写文件失败）→ 报错
```

每一层只负责自己的错误。PP 产出的是合法文本，LEX 产出的是合法 Token 流。
