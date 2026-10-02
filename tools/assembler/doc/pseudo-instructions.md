# 伪指令 + ABI 寄存器别名 实现计划

## 目标

1. **ABI 寄存器别名**：`ra`, `sp`, `a0`…`a3` 等可直接在源码中使用
2. **伪指令**：`mv`/`li`/`ret`/`jr`/`call`/`beqz`/`bnez`/`push`/`pop` 在汇编时展开为真实指令

## 设计原则

**单源维护**：ABI 寄存器名只在 C 头文件 `src/abi_regs.h` 定义一次，被 PP 和 parser 共享。不产生汇编源码级的 `.inc` / `.h` 文件。

## 流水线变更

```
PP 内:
  ↓ #include / #define 宏表填充
  ↓ 条件编译处理
  ↓ 注释剥离
  ↓
  ↓ 伪指令展开     ← 新增（在宏文本替换之前）
  ↓   │ mv/li/ret/jr/call/beqz/bnez/push/pop
  ↓   │ 操作数中 ABI 名通过 abi_regs.h 查 r0-r15
  ↓
  ↓ #define 文本替换 ← 现有 substitute_line()
  ↓
  输出文本 → lexer → parser
                     ↑ parse_reg() 也查 abi_regs.h
```

## 实现步骤

### Step 1: `src/abi_regs.h` — ABI 寄存器查表

```c
// 单头文件，不依赖其他模块
static inline int abi_reg_lookup(const char *name);
```

### Step 2: `src/parser.c` — `parse_reg()` 补充 ABI 名

在现有 `tok->lexeme[0] == 'r'` 检查后，加：

```c
if (tok->lexeme[0] != 'r') {
    int r = abi_reg_lookup(tok->lexeme);
    if (r < 0) return false;
    *reg = (uint8_t)r;
    advance(p);
    return true;
}
```

### Step 3: `src/preprocessor.c` — 伪指令展开

在 `substitute_line()` 前插入伪指令检查：

```
非指令行 → 是伪指令？→ 展开为真实指令文本 → 输出
                ↓ 否
           → 宏替换 → 输出
```

伪指令表（模板式）：

| 伪指令 | 模板 | 操作数 |
|--------|------|--------|
| `mv rd, rs` | `addi rd, rs, 0` | 2 reg |
| `li rd, imm` | `addi rd, zero, imm` | 1 reg + 1 imm |
| `ret` | `jalr zero, ra, 0` | 0 |
| `jr rs` | `jalr zero, rs, 0` | 1 reg |
| `call target` | `jal ra, zero, @target` | 1 label |
| `beqz rs, label` | `beq rs, zero, @label` | 1 reg + 1 label |
| `bnez rs, label` | `bneq rs, zero, @label` | 1 reg + 1 label |
| `push rs` | `addi sp, sp, -4` + `sw rs, 0(sp)` | 1 reg |
| `pop rd` | `lw rd, 0(sp)` + `addi sp, sp, 4` | 1 reg |

模板占位符：
- `$r` — 寄存器：查 ABI 名 → 输出 `rN`
- `$l` — 标签：原样输出
- `$i` — 立即数：原样输出
- `\n` — 换行（多条指令展开）

### Step 4: 测试

| 测试 | 验证内容 |
|------|---------|
| `mv r1, r2` | 展开为 `addi r1, r2, 0` |
| `li r1, 42` | 展开为 `addi r1, r0, 42` |
| `ret` | 展开为 `jalr r0, r1, 0` |
| `push ra` | 展开两行：`addi r2, r2, -4` `sw r1, 0(r2)` |
| `call func` | 展开为 `jal r1, r0, @func`（**PC 相对**；`@label` 是 S−P，只有 `jal` 语义匹配） |
| ABI 名直接使用 | `addi ra, sp, -16` 汇编通过 |

## 改动文件清单

| 文件 | 动作 |
|------|------|
| `src/abi_regs.h` | 新文件 |
| `src/preprocessor.c` | 加伪指令表 + 展开逻辑 |
| `src/parser.c` | `parse_reg()` 加 ABI 查表 |
| `test/test_runner.sh` | 加伪指令测试用例 |
