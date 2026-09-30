# MyRISC-32 Assembler 编码规范

## 1. 避免掩码操作，使用结构体位域

**禁止** 使用位移和掩码提取/设置字段：

```c
// ❌ 错误：掩码操作难读易错
uint8_t opcode = (instr >> 0) & 0xFF;
uint8_t rd     = (instr >> 8) & 0x0F;
uint8_t rs1    = (instr >> 12) & 0x0F;
uint16_t imm   = (instr >> 16) & 0xFFFF;

// 编码时
instr = (opcode << 0) | (rd << 8) | (rs1 << 12) | ((uint16_t)imm << 16);
```

**推荐** 使用联合体 + 结构体位域：

```c
// ✓ 正确：位域语义清晰
typedef union {
    struct {
        uint8_t  opcode;        // [7:0]
        uint8_t  rdr : 4;       // [11:8]
        uint8_t  rs1 : 4;       // [15:12]
        uint16_t simm;          // [31:16]
    } fields;
    uint32_t u32;
} instr_i_t;

// 编码
instr_i_t instr = {0};
instr.fields.opcode = OPCODE_ADDI;
instr.fields.rdr = rd;
instr.fields.rs1 = rs1;
instr.fields.simm = (uint16_t)imm;
return instr.u32;

// 解码
instr_i_t dec;
dec.u32 = instr_word;
uint8_t rd = dec.fields.rdr;
```

**位域布局原则：**
- 字段按字节序从低到高排列
- 跨字节字段使用完整类型（如 `uint16_t simm`）
- 位宽明确的字段使用位域（如 `: 4`）
- 联合体提供 `u32` 用于整体读写

---

## 2. 避免过长的 if-else-if 链

**禁止** 超过 2 层的 if-else-if：

```c
// ❌ 错误：难以阅读，易遗漏
if (opcode == OPCODE_ADDI) {
    // ...
} else if (opcode == OPCODE_SHLI) {
    // ...
} else if (opcode == OPCODE_SHRI) {
    // ...
} else if (opcode == OPCODE_LW) {
    // ...
} else if (opcode == OPCODE_JALR) {
    // ...
} else if (opcode == OPCODE_BEQ) {
    // ...
}
```

**推荐** 使用 switch 或查找表（LUT）：

### 2.1 Switch 分组（推荐用于解析）

```c
// ✓ 正确：按指令格式分组
switch (opcode) {
    // I-type: rd, rs1, imm
    case OPCODE_ADDI:
    case OPCODE_SHLI:
    case OPCODE_SHRI:
    case OPCODE_LW:
    case OPCODE_JALR:
        return parse_i_type(p, opcode, instr);
    
    // R-type: rd, rs1, rs2
    case OPCODE_ADD:
    case OPCODE_CMP:
    case OPCODE_AND:
    case OPCODE_OR:
    case OPCODE_SHL:
    case OPCODE_SHR:
        return parse_r_type(p, opcode, instr);
    
    // SW-type: rs1, rs2, imm
    case OPCODE_SW:
    case OPCODE_BEQ:
    case OPCODE_BNEQ:
    case OPCODE_BGT:
    case OPCODE_BLT:
        return parse_sw_type(p, opcode, instr);
    
    // 零操作数
    case OPCODE_NOP:
    case OPCODE_IRET:
        *instr = ((uint32_t)opcode) << 24;
        return true;
    
    default:
        return false;
}
```

### 2.2 查找表 LUT（推荐用于解码/分发）

```c
// ✓ 正确：LUT 用于静态分发
typedef struct {
    const char *name;
    InsnFormat format;
    uint8_t num_operands;
    uint8_t op_type;  // OP_REG, OP_IMM, OP_LABEL
} InsnInfo;

static const InsnInfo g_insn_lut[256] = {
    [OPCODE_NOP]  = { "nop",  FMT_NONE, 0, 0 },
    [OPCODE_ADDI] = { "addi", FMT_I,    3, OP_IMM },
    [OPCODE_BEQ]  = { "beq",  FMT_SW,   3, OP_LABEL },
    // ...
};

// 使用
const InsnInfo *info = &g_insn_lut[opcode];
if (info->format == FMT_I) {
    // ...
}
```

---

## 3. 识别并抽象重复模式

### 3.1 编码模式抽象

**识别：** I-type 指令（ADDI/SHLI/SHRI/LW/JALR）编码逻辑相同

```c
// ❌ 错误：重复代码
static uint32_t encode_addi(uint8_t rd, uint8_t rs1, int16_t imm) {
    instr_i_t instr = {0};
    instr.fields.opcode = OPCODE_ADDI;
    instr.fields.rdr = rd;
    instr.fields.rs1 = rs1;
    instr.fields.simm = (uint16_t)imm;
    return instr.u32;
}

static uint32_t encode_shli(uint8_t rd, uint8_t rs1, int16_t imm) {
    instr_i_t instr = {0};
    instr.fields.opcode = OPCODE_SHLI;
    instr.fields.rdr = rd;
    instr.fields.rs1 = rs1;
    instr.fields.simm = (uint16_t)imm;
    return instr.u32;
}
// ... 重复 5 次
```

```c
// ✓ 正确：抽象为通用函数
static uint32_t encode_i_type(uint8_t opcode, uint8_t rd, uint8_t rs1, int16_t imm) {
    instr_i_t instr = {0};
    instr.fields.opcode = opcode;
    instr.fields.rdr = rd;
    instr.fields.rs1 = rs1;
    instr.fields.simm = (uint16_t)imm;
    return instr.u32;
}

// 调用
*instr = encode_i_type(opcode, op1, op2, imm);
```

### 3.2 解析模式抽象

**识别：** 所有 I-type 指令的操作数解析模式相同（rd, rs1, imm/label）

```c
// ✓ 正确：通用解析函数
static bool parse_i_type(Parser *p, Opcode opcode, uint32_t *instr) {
    uint8_t rd, rs1;
    int16_t imm;
    
    if (!parse_reg(p, &rd)) return false;
    if (!expect(p, TOK_COMMA)) return false;
    if (!parse_reg(p, &rs1)) return false;
    if (!expect(p, TOK_COMMA)) return false;
    if (!parse_imm_or_label(p, &imm, p->pc)) return false;
    
    *instr = encode_i_type(opcode, rd, rs1, imm);
    return true;
}

// switch 分发
switch (opcode) {
    case OPCODE_ADDI:
    case OPCODE_SHLI:
    case OPCODE_SHRI:
    case OPCODE_LW:
    case OPCODE_JALR:
        return parse_i_type(p, opcode, instr);
}
```

### 3.3 立即数/标签解析抽象

**识别：** 多种指令支持 `@label` / `label` / `imm` 三种形式

```c
// ✓ 正确：通用解析函数
static bool parse_imm_or_label(Parser *p, int16_t *imm, uint32_t pc) {
    Token *tok = current_token(p);
    if (!tok) return false;
    
    switch (tok->type) {
        case TOK_AT:
            advance(p);
            tok = current_token(p);
            if (!tok || tok->type != TOK_IDENT) return false;
            // @label: 相对 PC
            *imm = (int16_t)(symtab_find(tok->lexeme) - (pc + 4));
            advance(p);
            return true;
        
        case TOK_IDENT:
            // label: 绝对地址
            *imm = (int16_t)symtab_find(tok->lexeme);
            advance(p);
            return true;
        
        case TOK_IMM:
            *imm = (int16_t)tok->value.imm_val;
            advance(p);
            return true;
        
        default:
            return false;
    }
}
```

### 3.4 解码模式抽象

**识别：** 同格式指令解码逻辑相同

```c
// ✓ 正确：按格式而非 opcode 解码
static void decode_and_print(FILE *out, uint32_t addr, uint32_t instr, uint8_t opcode) {
    InsnFormat fmt = opcode_to_format(opcode);
    const char *mnemonic = opcode_to_mnemonic(opcode);
    
    switch (fmt) {
        case FMT_NONE:
            fprintf(out, "//%08X %s\n", addr, mnemonic);
            break;
        
        case FMT_I: {
            instr_i_t dec; dec.u32 = instr;
            fprintf(out, "//%08X %s r%d, r%d, 0x%04X\n",
                   addr, mnemonic, dec.fields.rdr, dec.fields.rs1, dec.fields.simm);
            break;
        }
        
        case FMT_R: {
            instr_r_t dec; dec.u32 = instr;
            fprintf(out, "//%08X %s r%d, r%d, r%d\n",
                   addr, mnemonic, dec.fields.rdr, dec.fields.rs1, dec.fields.rs2);
            break;
        }
        
        case FMT_SW: {
            instr_sw_t dec; dec.u32 = instr;
            int16_t imm = (dec.fields.simm_hi4b << 12) | dec.fields.simm_lo12b;
            fprintf(out, "//%08X %s r%d, r%d, 0x%04X\n",
                   addr, mnemonic, dec.fields.rs1, dec.fields.rs2, (uint16_t)imm);
            break;
        }
    }
}
```

---

## 4. 指令定义集中化

**禁止** 在多处定义 opcode 或指令信息：

```c
// ❌ 错误：分散定义，易不一致
// parser.c
#define OPCODE_ADDI 0x01

// lexer.c
if (strcmp(word, "addi") == 0) return 0x01;

// test.c
assert(opcode == 0x01);
```

**推荐** 唯一定义在 `instruct_def.h`：

```c
// ✓ 正确：instruct_def.h 是唯一来源
typedef enum {
    OPCODE_NOP  = 0x00,
    OPCODE_ADDI = 0x01,
    // ...
} Opcode;

const InsnRecord g_insn_records[256] = {
    [OPCODE_ADDI] = { "addi", INSN_SEM_ALU_I },
    // ...
};

// 其他文件通过 API 访问
const char *mnemonic = opcode_to_mnemonic(opcode);
bool valid = opcode_is_valid(opcode);
```

---

## 5. 错误处理模式

### 5.1 统一错误标签

```c
static bool parse_instruction(Parser *p, uint32_t *instr) {
    switch (opcode) {
        case OPCODE_ADDI:
            if (!parse_reg(p, &op1)) goto err_reg;
            if (!expect(p, TOK_COMMA)) goto err_syntax;
            if (!parse_reg(p, &op2)) goto err_reg;
            if (!expect(p, TOK_COMMA)) goto err_syntax;
            if (!parse_imm_or_label(p, &imm, p->pc)) goto err_operand;
            *instr = encode_i_type(opcode, op1, op2, imm);
            return true;
    }
    
err_reg:
    fprintf(stderr, "错误：期望寄存器 (行 %zu)\n", line);
    return false;
err_syntax:
    fprintf(stderr, "错误：期望 ',' (行 %zu)\n", line);
    return false;
err_operand:
    fprintf(stderr, "错误：期望操作数 (行 %zu)\n", line);
    return false;
}
```

### 5.2 验证函数返回

```c
// ✓ 正确：检查所有返回值
if (!symtab_find(p->symtab, tok->lexeme, &label_addr)) {
    fprintf(stderr, "错误：未定义标签 '%s'\n", tok->lexeme);
    return false;
}
```

---

## 6. 测试覆盖要求

### 6.1 指令全覆盖

`test_all_insns.asm` 必须覆盖所有已注册指令：

```asm
// 零操作数 (FMT_NONE)
nop, iret

// I-type (FMT_I)
addi, shli, shri, lw, jalr

// R-type (FMT_R)
add, cmp, and, or, shl, shr, nor

// SW-type (FMT_SW)
sw, beq, bneq, bgt, blt
```

### 6.2 边界测试

```asm
// 立即数边界
addi r1, r0, -32768
addi r2, r0, 32767

// 分支边界
beq r0, r0, @near_label
beq r0, r0, @far_label
```

### 6.3 运行测试

```bash
make test_instruct   # 指令注册表 (13 项测试)
make test            # 词法分析
make test_parser     # 语法分析 + 二进制输出
make test_hex        # Verilog hex 输出
```

---

## 7. 代码审查清单

- [ ] 无掩码操作（`>>`, `<<`, `&` 用于字段提取/设置）
- [ ] 使用联合体 + 位域结构体
- [ ] 无超过 2 层的 if-else-if
- [ ] switch 覆盖所有 case 或有 default
- [ ] 重复代码已抽象为通用函数
- [ ] 指令信息仅定义在 instruct_def.h
- [ ] 错误处理有统一标签
- [ ] 新增指令已添加到测试

---

## 8. 快速参考

| 场景 | 推荐方案 |
|------|----------|
| 字段提取/设置 | 联合体 + 位域结构体 |
| 多分支选择 (>2) | switch 或 LUT |
| 同格式指令编码 | 通用 `encode_x_type()` |
| 同格式指令解析 | 通用 `parse_x_type()` |
| 立即数/标签解析 | `parse_imm_or_label()` |
| 指令信息访问 | `instruct_def.h` API |
| 错误处理 | goto 统一标签 |

---

_最后更新：2026-04-23_
