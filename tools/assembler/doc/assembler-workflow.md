# 汇编器工作流

## 流水线

```
 源文件(.asm)
      │
      ├──( --pp )
      │      ▼
      │  预处理展开文本
      │
      ├──( --lex )
      │      ▼
      │  Token 列表
      │
      └──( 默认 )
             ▼
      ① PP 预处理          透传（无 #include/#define 时不变）
      ② LEX 词法分析
      ③ PARSE 语法分析 (两趟)
      ④ OUTPUT (.hex / .bin)
```

## 数据流

| 模式 | 入口 | 处理 | 输出 |
|------|------|------|------|
| `--pp` | 读文件 | 预处理 (identity → 阶段二替换为 PP) | 展开后文本 |
| `--lex` | 读文件 | 词法分析 → `lexer_file()` | Token 列表 |
| 默认 | 读文件 | PP → LEX → PARSE → OUTPUT | .hex / .bin |

## 构建产物

```
make                                    → bin/myrisc32-none-abi-as
bin/myrisc32-none-abi-as -i src.asm -o out.hex -f hex    完整汇编 → hex
bin/myrisc32-none-abi-as -i src.asm -o out.bin           完整汇编 → bin
bin/myrisc32-none-abi-as -i src.asm -o out.pp --pp       仅预处理
bin/myrisc32-none-abi-as -i src.asm -o out.tok --lex     仅词法分析
bin/myrisc32-none-abi-as -h                              帮助
```

## 模块边界

```
main.c                 ← CLI 入口 + 模式分发
  │
preprocessor.c/h       ← 阶段二加入
  │  (展开后文本)
lexer.c/h              ← 依赖 instruct_def.h
  │  (Token[])
parser.c/h             ← 依赖 lexer.h + instruct_def.h
  │  (uint32_t[])
```

## 错误传递

```
PP 阶段错误 → 终止
LEX 阶段错误 → parser 报错 + 终止
PARSE 阶段错误 → 报错 + 终止
OUTPUT 阶段错误 → 报错
```
