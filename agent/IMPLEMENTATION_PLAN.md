# MyRISC-32 字符串字面量支持实现计划

## 问题概述

C 代码中的字符串字面量（如 `"hello world"`）在编译-汇编流程中丢失。

**原因链：**
1. **TCC 后端**（`myrisc32-gen.c`）：`tcc_output_file` 只输出了 `text_section`，`rodata_section`/`data_section` 的数据全部丢弃
2. **汇编器**（`tools/assembler/`）：不支持任何数据段伪指令（`.word`, `.byte`, `.asciz`, `.data` 等），`"` 字符串甚至没有词法定义

**修复范围：汇编器 + TCC 后端两端都需要改。**

---

## Phase 1：汇编器 — 数据段伪指令支持

### 1A. 词法器（lexer.c）

**新增 Token 类型（lexer.h）：**

```c
TOK_DATA,       // .data
TOK_RODATA,     // .rodata
TOK_TEXT,       // .text
TOK_BYTE,       // .byte
TOK_WORD,       // .word
TOK_ASCIZ,      // .asciz（C 风格，自动加 NUL）
TOK_ASCII,      // .ascii（不加 NUL）
TOK_ALIGN,      // .align
TOK_STRING,     // "..." 字符串字面量
```

**lexer.c `lexer_next_token` 修改：**

1. **`.` 分支扩展：** 在已有的 `.org` / `.label` 白名单基础上，增加：
   - `.data` → `TOK_DATA`
   - `.rodata` → `TOK_RODATA`
   - `.text` → `TOK_TEXT`
   - `.byte` → `TOK_BYTE`
   - `.word` → `TOK_WORD`
   - `.asciz` → `TOK_ASCIZ`
   - `.ascii` → `TOK_ASCII`
   - `.align` → `TOK_ALIGN`

2. **字符串字面量支持：** 在 `isalpha/c == '_'` 分支之前，增加 `c == '"'` 分支：
   ```c
   if (c == '"') {
       lexer_advance(lex); // 跳过起始 "
       char word[MAX_LEXEME_LEN];
       size_t wi = 0;
       while (lexer_peek(lex) != '"' && lexer_peek(lex) != '\0' && wi < MAX_LEXEME_LEN - 1) {
           c = lexer_advance(lex);
           if (c == '\\') {
               // 处理转义序列
               char next = lexer_peek(lex);
               switch (next) {
                   case 'n': word[wi++] = '\n'; lexer_advance(lex); break;
                   case 't': word[wi++] = '\t'; lexer_advance(lex); break;
                   case 'r': word[wi++] = '\r'; lexer_advance(lex); break;
                   case '\\': word[wi++] = '\\'; lexer_advance(lex); break;
                   case '"': word[wi++] = '"'; lexer_advance(lex); break;
                   default: word[wi++] = c; word[wi++] = next; lexer_advance(lex); break;
               }
           } else {
               word[wi++] = c;
           }
       }
       if (lexer_peek(lex) == '"') lexer_advance(lex); // 跳过结束 "
       word[wi] = '\0';
       tok.type = TOK_STRING;
       tok.value.string_val = strdup(word); // 需要添加 string_val 字段
       strncpy(tok.lexeme, word, sizeof(tok.lexeme) - 1);
       return tok;
   }
   ```

### 1B. 解析器数据结构（parser.c 内部）

**代码存储改造：从纯指令字变为字节流**

当前 `code[]` 是 `uint32_t` 数组，只能存指令。改为字节流方式：

```c
// 选项 A：混合存储（推荐）
#define MAX_CODE_BYTES 32768

// Parser 结构体增加：
typedef struct {
    // ...原有字段...
    uint8_t *code_bytes;    // 字节流输出缓冲区
    uint32_t *code_addrs;   // 对应地址
    size_t code_byte_count; // 字节总数
    // 段跟踪
    enum { SEC_TEXT, SEC_DATA, SEC_RODATA } current_section;
    // .align 记录
    uint32_t data_start;    // 数据段起始地址（从 .org 处对齐）
} Parser;
```

或者更简单的方案：

```c
// 选项 B：data 独立存储
#define MAX_DATA_BYTES 32768

typedef struct {
    uint32_t addr;
    uint8_t bytes[MAX_DATA_BYTES];
    size_t count;
} DataBlock;
```

**推荐选项 A（混合字节流）**——因为 hex 输出按地址排序，指令和数据的地址在同一个空间，用字节流统一管理最简单。

`pc` 在当前实现中追踪的是**字节地址**（目前每条指令 +4）。数据发射时也按字节计算即可。

### 1C. 解析器 — 数据伪指令处理器

**`pass2_generate_code` 中增加 case：**

```c
case TOK_BYTE: {
    // 解析一个或多个立即数，每个 8-bit
    do {
        Token *tok = current_token(p);
        if (!tok || tok->type != TOK_IMM) break;
        uint8_t val = (uint8_t)(tok->value.imm_val & 0xFF);
        emit_byte(p, val);
        advance(p);
        tok = current_token(p);
    } while (tok && tok->type == TOK_COMMA ? (advance(p), true) : false);
    break;
}

case TOK_WORD: {
    // 32-bit 值，小端序 4 字节
    expect(p, TOK_IMM);
    int64_t val = ...;
    emit_byte(p, val & 0xFF);
    emit_byte(p, (val >> 8) & 0xFF);
    emit_byte(p, (val >> 16) & 0xFF);
    emit_byte(p, (val >> 24) & 0xFF);
    break;
}

case TOK_ASCIZ: {
    // 字符串数据 + NUL 结尾
    expect(p, TOK_STRING);
    for (char *s = ...; *s; s++) emit_byte(p, *s);
    emit_byte(p, 0); // NUL
    break;
}

case TOK_ASCII: {
    // 字符串数据，不加 NUL
    expect(p, TOK_STRING);
    for (char *s = ...; *s; s++) emit_byte(p, *s);
    break;
}

case TOK_ALIGN: {
    // 对齐到 n 字节边界
    expect(p, TOK_IMM);
    uint32_t align = ...;
    uint32_t mask = align - 1;
    while (p->pc & mask) {
        emit_byte(p, 0); // 填充 0
    }
    break;
}

case TOK_DATA:
case TOK_RODATA:
case TOK_TEXT:
    // 仅记录当前段，为将来扩展
    p->current_section = ...;
    advance(p);
    break;
```

### 1D. 输出改造（`output_hex`）

当前是按 `uint32_t` 指令字输出的。改为按**字节数组 + 地址表**输出：

```c
static int output_hex(const char *path, uint8_t *bytes, uint32_t *addrs, size_t count) {
    // 输出每个字节，按地址排序
    // 地址连续时合并输出，不连续时加 @ 新地址行
    for (size_t i = 0; i < count; i++) {
        if (i == 0 || addrs[i] != addrs[i-1] + 1) {
            fprintf(out, "@%08X\n", (unsigned)addrs[i]);
        }
        fprintf(out, "%02X\n", bytes[i]);
    }
}
```

这样指令和数据都统一按字节输出，`$readmemh` 逐字节加载的逻辑不变。

### 1E. 标签解析 — 数据标签

`pass1_collect_symbols` 本身已支持识别 `name:` 形式的标签，数据段标签也会被记录。但需注意：

- 数据段标签在 pass1 阶段记录的 `pc` 应当正确反映数据地址
- `emit_byte` 需要正确更新 `pc`

---

## Phase 2：TCC 后端 — 多 Section 输出

### 2A. `tcc_output_file` 修改

当前：
```c
Section *s = s1 ? s1->text_section : NULL;
```

改为遍历全部 section：
```c
int tcc_output_file(TCCState *s1, const char *filename) {
    Section *secs[] = {
        s1->text_section,
        s1->rodata_section,
        s1->data_section,
        s1->bss_section,
    };
    
    // 计算各 section 基地址
    uint32_t base_addr = 0;
    for (int i = 0; i < 4; i++) {
        Section *s = secs[i];
        if (!s || !s->data || s->data_offset == 0) continue;
        
        // 设置 section 基地址
        s->sh_addr = base_addr;
        
        if (s == s1->bss_section) {
            // BSS 不输出数据，只记录大小
            base_addr += s->data_offset;
            continue;
        }
        
        // 输出 section 数据
        for (int j = 0; j < s->data_offset; j++) {
            // 输出每个字节到 hex 文件
            output_byte(base_addr + j, s->data[j]);
        }
        base_addr += s->data_offset;
    }
    // ...
}
```

### 2B. `apply_relocations` 修改

当前只处理 `R_MYRISC32_PC` 一种重定位类型。对于跨 section 引用（text→rodata），需要：

1. 新增重定位类型 `R_MYRISC32_ABSOLUTE`（或 `R_MYRISC32_HI20`/`R_MYRISC32_LO12`）
2. `load_symaddr` 生成符号引用时使用绝对地址重定位而非 PC 相对
3. `apply_relocations` 遍历所有 section 的 reloc 条目

具体修改：

```c
static void apply_relocations(Section *s) {
    // 遍历所有 section 的重定位
    for (int si = 0; si < s1->nb_sections; si++) {
        Section *sec = s1->sections[si];
        if (!sec->reloc) continue;
        
        Elf32_Rel *rel = (Elf32_Rel *)sec->reloc->data;
        for (int i = 0; i < sec->reloc->data_offset / sizeof(Elf32_Rel); i++) {
            int sym_index = ELF32_R_SYM(rel[i].r_info);
            int type = ELF32_R_TYPE(rel[i].r_info);
            
            // 查找符号
            Elf32_Sym *sym = &((Elf32_Sym *)symtab_section->data)[sym_index];
            
            if (type == R_MYRISC32_PC) {
                // PC 相对：计算偏移
                uint32_t target = sym->st_value + sym->st_shndx ? ... : 0;
                uint32_t pc = ...;
                int32_t offset = target - pc;
                // 填入 LUI 或 ADDI 的立即数字段
            } else if (type == R_MYRISC32_HI20) {
                // 绝对地址高 20 位：填入 LUI
                uint32_t target = sym->st_value + section_base(sym->st_shndx);
                uint32_t hi20 = (target + 0x800) >> 12;
                // 修改 LUI 指令的 uimm20 字段
            }
        }
    }
}
```

### 2C. `load_symaddr` 修改

符号地址引用改为绝对地址：

```c
static void load_symaddr(int r, Sym *sym) {
    if (sym->v.shndx == SHN_CONST) {
        // 整数常量：已有正确实现
        ...
        return;
    }
    // 符号：需要 LUI + ADDI 完整绝对地址
    greloca(cur_text_section, sym, ind, R_MYRISC32_HI20, fc);
    o(EL(0, 0)); /* placeholder for LUI */
    greloca(cur_text_section, sym, ind, R_MYRISC32_LO12, fc);
    o(EI(0, 0, 0, 0)); /* placeholder for ADDI */
}
```

### 2D. `-S`（汇编输出）模式支持

如果 `-S` 模式也要支持字符串，需在 `gen_asm_output` 中增加：

```c
// 输出 rodata 段
if (s1->rodata_section->data_offset > 0) {
    fprintf(out, ".rodata\n");
    // 输出每个字符串/数据
    for (...) {
        fprintf(out, ".asciz \"%s\"\n", str);
    }
    fprintf(out, ".text\n");
}
```

---

## Phase 3：集成测试

### 测试用例

```c
#define out *(char*)0x10400
void main() {
    const char* msg = "hello world";
    char* p = msg;
    while(*p) out = *p++;
}
```

### 测试步骤

1. `myrisc32-none-abi-tcc -S /tmp/main.c -o /tmp/main.asm` → 应产出 `.asciz` 数据
2. `myrisc32-none-abi-as -i /tmp/main.asm -o /tmp/main.hex -f hex` → 应包含字符串数据
3. `make cputb` → 仿真应输出 "hello world"

---

## 工作顺序

```
Phase 1A (Lexer tokens) ──→ Phase 1B (Parser data structures)
                                    ↓
                Phase 1C (Parse handlers) ──→ Phase 1D (Output)
                                    ↓
Phase 2A (TCC section output) ←── Phase 2B/2C (Relocations)
                                    ↓
                         Phase 3 (Integration test)
```

**推荐从 Phase 1（汇编器）开始**，因为：
1. 汇编器改动自包含，可以独立测试
2. 汇编器有了数据支持后，可以手工写汇编测试字符串加载
3. TCC 后端的改动依赖汇编器的支持才能完整测试

---

## 文件清单

| 文件 | 改动量 | 说明 |
|------|--------|------|
| `tools/assembler/src/lexer.h` | 小 | 新增 Token 类型、Token 联合体加 string_val |
| `tools/assembler/src/lexer.c` | 中 | .xxx 白名单扩展 + 字符串字面量词法 |
| `tools/assembler/src/parser.c` | 大 | 字节流存储、数据伪指令处理、输出改造 |
| `tools/assembler/src/parser.h` | 小 | 无须外部 API 变更 |
| `tools/tcc-src/myrisc32-gen.c` | 中 | 多 section 输出 + 重定位修复 |

---

*编写于 2026-05-07*
