# MyRISC-32 开发工作流

> 本文档描述添加/修改指令的完整流程，以及常见问题的调试方法。

---

## 一、添加新指令的 8 层工作流

每条指令涉及 **8 个层**，必须全部对齐才能正确工作。推荐按以下顺序走：

```
① ALU (alu.v)                  ← 最底层：运算实现
② 微码宏 (mux_macros.h)        ← 控制信号组合定义
③ 微码源 (mcode_srcs/)         ← 每条指令的微码行为
④ 编译微码 → mcode_init.hex    ← ROM 初始化数据
⑤ 汇编器 opcode 枚举            ← instruct_def.h
⑥ 汇编器 opcode 映射 + 表      ← instruct_def.c + instruct_def.h
⑦ 汇编器语义处理                ← parser.c（伪指令转换）
⑧ 文档 + 测试                   ← doc/ + test-instr/ + tools/assembler/test/
```

> **原则**：从底层向上层改。微码是最接近硬件的层，先确认硬件行为，再往上对齐汇编器。

---

### 1️⃣ ALU（运算单元）

文件：`alu.v`

```verilog
localparam OP_ADD = 1;
// ...
```

`operate[3:0]` 信号由微码的 `au.operate[3:0]` 驱动（控制字 bits 11:8），在
`case(operate)` 中实现运算逻辑。2026-10 曾把控制字 bit12 回收成 `operate[4]`
扩到 5 bit，但 ALU 结果选择器因此从 16:1 变 32:1、多一层 MUX2_LUT8 级联，
放置器在 71% LUT4 下摆不下（2026-10-18 的 pnr ERROR），所以**又收回 4 bit**：

```verilog
OP_GSHL = 7,  // 统一移位（rs2[5]控制方向）
OP_SEXT8= 8,  // 8→32 符号扩展（原 GROL 的码）
OP_SRA  = 11, // 算术右移（p2[4:0] 是移位量）
OP_SEXT16=13, // 16→32 符号扩展（原 MULH 的码）
```

**已经实现的 ALU 操作：**

| 操作 | 常量 | 值 |
|------|------|:--:|
| NOP | OP_NOP | 0 |
| ADD | OP_ADD | 1 |
| SUB | OP_SUB | 2 |
| AND | OP_AND | 3 |
| OR | OP_OR | 4 |
| XOR | OP_XOR | 5 |
| NOR | OP_NOR | 6 |
| SHL(统一) | OP_GSHL | 7 |
| SEXT8(符号扩展) | OP_SEXT8 | 8 |
| CMP(有符号) | OP_CMP | 9 |
| CMPU(无符号) | OP_CMPU | 10 |
| SRA(算术右移) | OP_SRA | 11 |
| MULL(乘法低 32 位) | OP_MULL | 12 |
| SEXT16(符号扩展) | OP_SEXT16 | 13 |
| DIVU(除法) | OP_DIVU | 14 |
| REMU(取余) | OP_REMU | 15 |

> 2026-10-18 收回 4 bit 的腾码方式：删 **GROL**（码 8，连带 `rol`/`roli`
> 两条指令）和 **MULH**（码 13，从来没有指令用到它，死码）。空出的 8/13 给
> SEXT8/SEXT16；11 原本就是空码，给 SRA。这样 16 个码全用满，结果选择器
> 回到 16:1（LUT7 封顶，没有 LUT8 层）。

---

### 2️⃣ 微码宏定义

文件：`tools/mcode_processor/rules/mux_macros.h`

将 ALU 操作映射为控制信号组合，供微码源文件引用：

```c
// 固定语法：`#define 宏名 "alu_op[n] & ... & alu_op[0]"`
#define alu_op_add  "alu_op[0]"          // 1
#define alu_op_gshl "alu_op[2] & alu_op[1] & alu_op[0]"  // 7 = 0b0111
```

**已有 ALU 宏：**

| 宏 | 展开 | 对应 ALU 操作 |
|----|------|:-------------:|
| `alu_op_add` | `alu_op[0]` | ADD(1) |
| `alu_op_sub` | `alu_op[1]` | SUB(2) |
| `alu_op_and` | `alu_op[1] & alu_op[0]` | AND(3) |
| `alu_op_or` | `alu_op[2]` | OR(4) |
| `alu_op_xor` | `alu_op[2] & alu_op[0]` | XOR(5) |
| `alu_op_nor` | `alu_op[2] & alu_op[1]` | NOR(6) |
| `alu_op_gshl` | `alu_op[2] & alu_op[1] & alu_op[0]` | GSHL(7) |
| `alu_op_sext8` | `alu_op[3]` | SEXT8(8) |
| `alu_op_cmp` | `alu_op[3] & alu_op[0]` | CMP(9) |
| `alu_op_cmpu` | `alu_op[3] & alu_op[1]` | CMPU(10) |
| `alu_op_sra` | `alu_op[3] & alu_op[1] & alu_op[0]` | SRA(11) |
| `alu_op_sext16` | `alu_op[3] & alu_op[2] & alu_op[0]` | SEXT16(13) |

**非 ALU 控制信号宏：**

| 宏 | 展开 | 用途 |
|----|------|------|
| `imm_use_rdr` | `imm_use_field` | 使用指令立即数 |
| `alup2_sel_rd2` | `""`(空) | ALU 第二操作数=寄存器rd2 |
| `alup2_sel_sximm16` | `alup2_sel` | ALU 第二操作数=符号扩展立即数 |
| `rf_wd_sel_alu` | `rf_wd_src_sw[0]` | 写回寄存器值=ALU 结果 |
| `rf_wd_sel_pc` | `rf_wd_src_sw[1]` | 写回寄存器值=PC |
| `pc_branch_beq` | `pc_branch_type[0]` | 相等跳转 |
| `pc_branch_bne` | `pc_branch_type[1]` | 不等跳转 |
| `pc_branch_bgt` | `pc_branch_type[1] & pc_branch_type[0]` | 大于跳转 |
| `pc_branch_blt` | `pc_branch_type[2]` | 小于跳转 |

---

### 3️⃣ 微码源文件

目录：`tools/mcode_processor/mcode_srcs/`

文件名格式：`{opcode_hex}-{指令名}`（如 `01-addi`）。

文件内容是一行或多行控制信号表达式（每行 = 一个微码步 beat）：

```
// ⚠ 下面这几行仍是**迁移前**的旧信号名（alup2_sel_* / rf_wd_sel_* / mem_using_stat …），
//   抄之前请对照现役定义：tools/mcode_processor/rules/mux_macros.h 与
//   rules/signal_pos_map.txt。原来的 pc_fw_en 已于 2026-10-11 删除（死信号，
//   见 rtl-design/mctrl_signal_bitmap_v2.vh）。

// ALU R-type 模板
`alup2_sel_rd2` & `alu_op_gshl` & `rf_wd_sel_alu` & rf_we

// 分支指令模板
`imm_use_rdr` & `alup2_sel_rd2` & pc_branch_en & `pc_branch_beq`

// 加载指令模板
`imm_use_rdr` & `alup2_sel_sximm16` & ... & mem_using_stat & ...

// Ifetch 多步模板
`imm_use_rdr` & req_valid & mc_wait_signum[0]  // step 0: 发起总线请求
(mc_wait_signum[0] ? 0 : ...)  // step 1-2: 等待回应
ir_we                                    // step 3: 锁存指令
```

**实现步骤：** 从已有的同类指令复制一份，只改需要的宏名：

```bash
cp mcode_srcs/11-add mcode_srcs/{opcode}-{新指令}
# 然后编辑修改 alu_op_xxx
```

---

### 4️⃣ 编译微码 → `mcode_init.hex`

```bash
cd tools/mcode_processor
# 需要重新编译 mcode_processor 本身
make clean && make
./bin/mcode-processor
```

这会重新扫描 `mcode_srcs/`，生成 `output/*.hex` 并合并为 `data/mcode_init.hex`。

`mcode_init.hex` 中的地址 = `{opcode[7:0], step[3:0]}`（`$readmemh` 格式）。

---

### 5️⃣ 汇编器 opcode 枚举

文件：`tools/assembler/src/instruct_def.h`

```c
#define OPCODE_ADDI  0x01
#define OPCODE_SHRI  0x02  // 新加
#define OPCODE_ROL   0x16  // 新加
// ...
```

---

### 6️⃣ 汇编器 opcode 映射表

文件：`tools/assembler/src/instruct_def.c`

```c
// g_insn_records[]: opcode → 助记符、语义类型、编码格式
[OPCODE_ADDI] = { "addi",    INSN_SEM_ALU_I,   INSN_FMT_ADDI },
[OPCODE_SHRI] = { "shli",    INSN_SEM_ALU_I,   INSN_FMT_ADDI },
```

| 字段 | 说明 |
|------|------|
| 助记符 | 汇编语言中的指令名 |
| 语义类型 | `INSN_SEM_ALU_R` / `INSN_SEM_ALU_I` / `INSN_SEM_BRANCH` / … |
| 编码格式 | I-type: `INSN_FMT_ADDI`, R-type: `INSN_FMT_SLL`, SW-type: `INSN_FMT_SW` |

伪指令映射（如 `shri` → `shli`）：

```c
// instruct_def.c 底部的伪指令重映射表
{ "shri", INSN_SEM_ALU_I, INSN_FMT_ADDI, OPCODE_SHRI },
```

---

### 7️⃣ 汇编器语义处理

文件：`tools/assembler/src/parser.c`

每种语义类型有对应的 handler，在 `handle_sem_*` 中处理操作数和输出编码。如果新增的指令使用了已有格式，通常不需要改这里。

**需要改 `parser.c` 的情况：**

- 新增指令格式（目前已有：addi、sll、sw、lw）
- 新增伪指令（用 `src/preprocessor.c` 的 PP 层展开）
- 修改已有的操作数规则

**PP 伪指令展开**（`preprocessor.c`）支持模板：

```c
template: "mv $r(rd), $r(rs)" → "addi rd, rs, 0"
```

已实现伪指令：

| 伪指令 | 展开 |
|--------|------|
| `mv rd, rs` | `addi rd, rs, 0` |
| `li rd, imm` | `addi rd, r0, imm` |
| `ret` | `jalr r0, r1, 0` |
| `jr rs` | `jalr r0, rs, 0` |
| `call target` | `jal r1, r0, @target`（PC 相对） |
| `beqz rs, label` | `beq rs, r0, @label` |
| `bnez rs, label` | `bneq rs, r0, @label` |
| `push rs` | `addi r2, r2, -4` + `sw rs, r2, 0` |
| `pop rd` | `lw rd, r2, 0` + `addi r2, r2, 4` |
| `shri rd, rs1, imm` | `shli rd, rs1, imm`（方向由 imm[5] 控制） |
| `shr rd, rs1, rs2` | `shl rd, rs1, rs2`（方向由 rs2[5] 控制） |
| `nop` | `addi r0, r0, 0` |

---

### 8️⃣ 测试

**汇编器单元测试**（`tools/assembler/test/`）：

```
test/test_runner.sh  ← 主入口，自动扫描 test/ 下所有 .asm 测试
```

测试文件格式：`.asm` 文件含 `# TEST` 注释标注预期输出。

新增测试：在 `test/` 下创建 `.asm` 文件，运行 `bash test/test_runner.sh` 验证。

**集成测试**（`data/test-instr/*.asm`）：

直接在 CPU 仿真中跑的测试程序，通过 `addi zero, reg, 0` 在波形中查看寄存器值。

**生成 `ram_init.hex`：**

```bash
cd tools/assembler
./bin/myrisc32-none-abi-as -i ../data/test-instr/test_xxx.asm -o ../../data/ram_init.hex -f hex
```

---

## 二、指令格式编码参考

每条指令的机器码解析方法：读取 4 字节（`{byte[3], byte[2], byte[1], byte[0]}` 大端序），按位域解码。

### SW-type（分支 / 存储）

```
31:20     19:16  15:12  11:8   7:0
simm[11:0] rs2    rs1   simm    opcode
                     [3:0]  [3:0]
```

**汇编器编码结构**（`instruct_def.h`）：

```c
typedef union {
    struct {
        uint8_t opcode;        // 字节 0 (LSB)
        uint8_t simm_hi4b : 4; // 字节 1 低半
        uint8_t rs1 : 4;       // 字节 1 高半
        uint8_t rs2 : 4;       // 字节 2 低半
        uint16_t simm_lo12b : 12; // 字节 2 高半 + 字节 3
    } fields;
    uint32_t u32;
} instr_sw_t;
```

**编码示例**：`bneq t0(r8)，t1(r9)，+8`

```
十六进制：22 80 49 00
解析：
  byte[0] = 0x22 → opcode = 0x22 (bneq)
  byte[1] = 0x80 → simm_hi4b=0, rs1=8 (t0)
  byte[2] = 0x49 → simm_lo12b低半=4, rs2=9 (t1)
  byte[3] = 0x00 → simm_lo12b高半=0
  simm16 = (0 << 12) | 0x004 = 4
```

### ADDI-type（I 型 ALU）

```
31:16    15:12  11:8   7:0
simm16   rdr     rs1   opcode
```

### SLL-type（R 型 ALU）

```
31:20    19:16  15:12   11:8  7:0
pad12    rs2     rdr     rs1   opcode
```

---

## 三、调试工作流

### 3.1 分支指令跳错地址

**症状**：分支跳转了，但目标地址不对。

**排查步骤**：

1. **看汇编输出**：工具 `tools/assembler/bin/myrisc32-none-abi-as` 输出带注释的 hex，看分支最后的 imm 值是否正确。
2. **验证期望目标**：标签地址表（如 `test1_target -> 0x001C`），计算硬件期望的偏移。
3. **确认硬件 PC 计算公式**：pcptr.v 中 `always @ (posedge ~clk)` 的逻辑：
   ```verilog
   if(fw_en) begin
     if(branch_sign) data = data + branch_offset;
     else data = data + 4;
   end
   ```
   **关键**：硬件用当前 data（原始 PC）直接加 offset，**没有隐式 +4**。
4. **比对汇编器公式**：`parser.c` 中：
   ```c
   // ✅ 正确的公式
   imm = label_addr - p->pc;
   // ❌ 错误的公式（导致所有分支差4字节）
   // imm = label_addr - (p->pc + 4);
   ```
5. **修正后重新编译**：`make clean && make`，重跑测试，重生成 `ram_init.hex`。

### 3.2 新指令完全没执行 / NOP 卡死

**检查链条**（从波形往回推）：

```
波形无变化
  ← 寄存器没写 ← rf_we 没置位
    ← 微码没执行到 ← mcode_init.hex 没有对应 opcode 条目
      ← mcode_srcs/ 文件名 opcode 写错了
      ← mcode_processor 没重新编译/运行
```

### 3.3 指令执行了但结果错误

**排查路径**：

1. **ALU 算错了？**→ 波形看 `operate[3:0]` 值，对照 `alu.v` 的 `OP_xxx` 常量
2. **操作数错了？**→ 检查 `alup2_sel` 信号（用 rd2 还是 simm32）
3. **写到错误寄存器？**→ 检查 `rdr` 和 `rf_we`
4. **指令解码错了？**→ 检查 hex 字节序和位域映射

### 3.4 汇编器报错或不生成预期编码

1. 确认 `.asm` 文件使用正确的语法（`$` 前缀 for PP 伪指令，`@` 前缀 for 标签引用）
2. 先跑 `make clean && make` 重新编译汇编器
3. 手动用 `./bin/myrisc32-none-abi-as -i test.asm -o out.hex -f hex` 测试
4. 对照 `doc/assembly_syntax.md` 确认指令格式

---

## 四、`ram_init.hex` 与仿真配置

### 当前测试程序

`ram_init.hex` 是仿真时 CPU 从 `$readmemh` 加载的初始 RAM 内容。目前包含的测试程序：

| 文件 | 内容 | 上次更新 |
|------|------|----------|
| `test_branch.asm` | 9 组分支测试（beq/bneq/bgt/blt 全覆盖） | 2026-05-04 |
| `test_rtype.asm` | 49 条 ALU R-type（cmp/cmpu 全覆盖） | 2026-05-04 |
| `test_shift.asm` | 26 条 shl/shli/rol/roli（左右双向） | 2026-05-04 |

切换测试程序：

```bash
cd tools/assembler
./bin/myrisc32-none-abi-as -i ../data/test-instr/test_xxx.asm -o ../../data/ram_init.hex -f hex
```

> **注意**：每次覆盖 `ram_init.hex` 后，之前的仿真结果会无效——必须重新启动仿真才能看到新测试程序的行为。

---

## 五、常用命令速查

```bash
# 编译汇编器
cd tools/assembler && make clean && make

# 运行汇编器测试（64 项）
cd tools/assembler && bash test/test_runner.sh

# 汇编单个文件 → ram_init.hex
cd tools/assembler && ./bin/myrisc32-none-abi-as \
  -i ../data/test-instr/test_branch.asm \
  -o ../../data/ram_init.hex -f hex

# 重新编译微码处理器
cd tools/mcode_processor && make clean && make && ./bin/mcode-processor

# 查看 hex 输出（带注释）
cd tools/assembler && ./bin/myrisc32-none-abi-as \
  -i ../data/test-instr/test_branch.asm \
  -o /tmp/out.hex -f hex
```
