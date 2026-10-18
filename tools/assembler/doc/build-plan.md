# 汇编器构建计划

## 架构重构

当前入口 `main()` 内嵌在 `parser.c` 的 `#ifdef test_parser` 里，制作 `bin/parser_test`。

目标入口：独立的 `src/main.c`，输出 `bin/myrisc32-none-abi-as`。

```
src/
├── main.c              ← 新增：主入口
├── parser.c            ← 抽离 main()，只保留 parser 模块
├── parser.h
├── lexer.c
├── lexer.h
├── instruct_def.c
├── instruct_def.h
├── preprocessor.c       ← 阶段二新增
└── preprocessor.h       ← 阶段二新增
```

## 分阶段

### 阶段一：主体验证（当前）

已验证的改动：

| 文件 | 状态 |
|------|------|
| `instruct_def.h` | ✅ 枚举改名 |
| `instruct_def.c` | ✅ 记录表改名 |
| `lexer.c` | ✅ shri/shr 别名 |
| `parser.c` | ✅ shri bit5 处理 + 注释 |

先把 `main()` 从 `parser.c` 拆到 `main.c`，构建 `bin/myrisc32-none-abi-as`，验证：

- [x] 编译通过
- [x] `as -i test.asm -o test.hex -f hex` 能跑
- [x] shli/shl 编码正确（roli/rol 已于 2026-10-18 随 GROL 码删除）
- [x] shri/shr 伪指令别名正确
- [x] 所有测试汇编不报错
- [x] `--pp` 透传源文件
- [x] `--lex` 输出 Token 列表
- [x] `-h` 帮助

### 阶段二：再加 PP

阶段一跑通后，再新增 `preprocessor.c/h`：

```
新增: tools/assembler/src/preprocessor.c
新增: tools/assembler/src/preprocessor.h
新增: tools/assembler/src/main.c    ← PP 入口也在这里处理
修改: tools/assembler/src/parser.c  ← parser_file() 加预处理调用
修改: Makefile                      ← 加入 preprocessor.c
```

PP 模块独立，不影响已有逻辑。加 PP 前后，所有测试汇编产出应完全一致（没有 `#include`/`#define` 的话，PP 就是透传）。

## 原因

1. **避免两头堵**：如果 PP 和指令改名混在一起，出了 bug 不知道是哪边的
2. **微码/MCU 侧已改完**：mcode_init.hex 已重编，不跑通汇编器就白做了
3. **可以边跑边试**：汇编器主体验证不依赖 PP，PP 验证依赖主体先跑通
