# 指令修改检查清单

> 增删一条指令要牵动 7 个层，推荐按以下顺序逐一确认。

## 推荐修改顺序

```
① 指令集手册  ──→  ② 微码宏  ──→  ③ 微码源  ──→  ④ 编译微码
                                                        ↓
                    ⑦ 测试       ←  ⑥ ALU        ←  ⑤ 汇编器
```

这样走的原因：先定义好"要做什么"（文档），然后从最底层（微码）向上改到最上层（ALU），最后用测试兜底。

---

## 各层详解

### ① 指令集手册 — `instruct-doc.txt`

描述指令的行为、操作数、编码格式。**先写清楚文档再动手实现。**

```
shl rd rs1 rs2 pad12  // 修改后：统一移位
rd = rs2[5] ? rs1 >> rs2[4:0] : rs1 << rs2[4:0]
```

### ② 微码宏定义 — `tools/mcode_processor/rules/mux_macros.h`

定义控制信号的组合逻辑宏，供微码源文件引用。

```c
#define alu_op_gshl "alu_op[2] & alu_op[1] & alu_op[0]"
```

### ③ 微码源文件 — `tools/mcode_processor/mcode_srcs/`

每个指令一个文件：`{opcode_hex}-{指令名}`。

```
15-shl    → opcode 0x15 的微码
02-shli   → opcode 0x02 的微码
```

内容是一行或多行信号连接（每行 = 一个微码步）：

```
`alup2_sel_rd2` & `alu_op_gshl` & `rf_wd_sel_alu` & rf_we & ...
```

### ④ 编译微码

```bash
# 重新编译 mcode_srcs/ → output/*.hex
# 合并到 data/mcode_init.hex
```

`mcode_init.hex` 是 mcode_ctrl.v 的 ROM 初始化数据，地址 = `{opcode[7:0], step[3:0]}`。

### ⑤ 汇编器

三层文件：

| 文件 | 用途 |
|------|------|
| `tools/assembler/src/instruct_def.h` | opcode 枚举值定义 |
| `tools/assembler/src/instruct_def.c` | opcode → 助记符映射表 |
| `tools/assembler/src/parser.c` | 指令语义解析 |
| `tools/assembler/src/preprocessor.c` | `pseudo_table`：伪指令文本展开（如 `not` → `nor rd, rs, r0`） |

当前操作码空间：

```
0x00-0x0F: 特殊 + I-type ALU
0x11-0x18: R-type ALU
0x1A-0x1D: R-type ALU（乘除）
0x1F:      R-type ALU (nor)
0x20-0x24: 跳转/分支
0x31-0x35: 加载（lw/lbu/lb/lhu/lh）
0x41-0x42: 存储
0x50:      特殊 (iret)
```

伪指令在 `preprocessor.c` 的 `pseudo_table` 里做文本展开（如 `not` → `nor rd, rs, r0`），
方向类别名 `shri` / `shr` 在 `lexer.c` / `parser.c` 里处理；两者都不占 opcode。

### ⑥ ALU — `alu.v`

`localparam OP_xxx` + `case(operate)` 分支。`operate[3:0]` 由微码的 `alu_op[3:0]` 驱动。

```verilog
OP_GSHL = 7,
```

### ⑦ 测试

| 文件 | 用途 |
|------|------|
| `data/test-instr/*.asm` | 集成测试 |
| `tools/assembler/test/*.asm` | 汇编器单元测试 |

---

## 自检清单

```
□ ① instruct-doc.txt — 指令文档先行
□ ② mux_macros.h — 新控制信号宏加了吗
□ ③ mcode_srcs/ — 文件建了/改了没（文件名 opcode hex 不重复）
□ ④ data/mcode_init.hex — 重新编译生成
□ ⑤ 汇编器改全了吗
   □ instruct_def.h — opcode 枚举不冲突
   □ instruct_def.c — g_insn_records[] 映射
   □ parser.c — 语法解析（伪指令转换）
□ ⑥ alu.v — operate case + localparam
□ ⑦ 测试文件更新

编译确认:
□ 汇编器 make 通过
□ iverilog 仿真通过
□ 旧测试程序不崩（不改兼容性的前提下）
```

---

## 本次(2026-05-04)添加 bge/ble 分支的进度

```
✅ ① 指令集手册    已改 — doc/assembly_syntax.md
✅ ② 微码宏       已改 — 新增 pc_branch_bge/ble
✅ ③ 微码源      已改 — 新增 25-bge / 26-ble
✅ ④ data/mcode_init.hex  已更新 — @250/@260
✅ ⑤ 汇编器      已改 — instruct_def.h/.c 枚举+映射
🟩 ⑥ ALU         不需改 — GQF/LQF 已存在
✅ ⑦ 测试文件    已更新 — test_bge_ble.asm
```

## 本次(2026-05-04)删除 SHL/SHR + 增加 ROL 的进度

```
✅ ① instruct-doc.txt      已改 — shli/shl 改为统一移位, roli/rol 新增
✅ ② mux_macros.h          已改 — 新增 alu_op_gshl, alu_op_grol
✅ ③ mcode_srcs/           已改 — 02-shli/15-shl 用 gshl, 03-roli/16-rol 用 grol
✅ ④ data/mcode_init.hex   已重新编译
✅ ⑤ 汇编器                已改 — 枚举/记录表/伪指令映射
✅ ⑥ alu.v                 已改 ✅
□ ⑦ 测试文件              不需改（汇编器伪指令映射）
```

## 本次(2026-10-18) ALU 收回 4-bit 操作码：删 GROL/MULH，SEXT8/SEXT16 落 8/13

背景：2026-10 为塞 sext8/sext16 把控制字 bit12 回收成 `operate[4]`，ALU 结果
选择器 16:1 → 32:1、多一层 `MUX2_LUT8` 级联，全功能配置（LUT4 71%、MUX2_LUT8
208 个）在 nextpnr 放置阶段报 `Unable to find legal placement for ... MUX2_LUT7
after 86638867 attempts`，fmax 估计也从 46.42MHz 掉到 34.44MHz。

处置：收回 4 bit，腾码删掉两个操作（SRA 留在原先的空码 11 不动）：

| 码 | 原 | 现 |
|----|----|----|
| 8  | `OP_GROL`（rol/roli 用） | `OP_SEXT8` |
| 11 | （空码） | `OP_SRA`（保留） |
| 13 | `OP_MULH`（无指令可达，死码） | `OP_SEXT16` |

```
✅ ① rtl-design/alu.v                  operate 回 4 bit；删 GROL/MULH 分支
✅ ② mctrl_signal_bitmap_v2.vh         alu_operate = mctrl_signal[11:8]，bit12 空出
✅ ③ cpu_2bus_ver.v                    alu_operate wire 收窄到 [3:0]
✅ ④ mcode_processor/rules/            删 au.operate[4]/grol/muluh，sext8/16 改码 8/13
✅ ⑤ mcode_srcs/                       删 03-roli、16-rol；其余 sext 微码不动
✅ ⑥ data/mcode_init.hex / oem.hex     重新生成 — 80 字 / 44 条指令
✅ ⑦ 汇编器                           删 OPCODE_ROLI(0x03)/OPCODE_ROL(0x16)，测试计数 47→45
✅ ⑧ 测试                             test_ir 的 [1]/[11] 换成 srai/sra；test-comb 同步
✅ ⑨ 文档                             OPCODES / assembly_syntax / workflow 同步
```

## 本次(2026-10-18 晚) 加逻辑立即数 andi / ori / xori

和之前"补 ALU 操作"不同，这三条**不需要动 ALU/RTL**：ALU 本来就有
AND/OR/XOR，I 型微码前缀 `i_exec` 已经把第二操作数选成 `sximm16`，
所以每条只有一行微码，和 addi/subi 同构：

```
andi rd, rs1, imm16   ; 0x0A   mcode_srcs/0A-andi   `i_exec` & `alu_op_and`
ori  rd, rs1, imm16   ; 0x0B   mcode_srcs/0B-ori    `i_exec` & `alu_op_or`
xori rd, rs1, imm16   ; 0x0C   mcode_srcs/0C-xori   `i_exec` & `alu_op_xor`
```

⚠ 立即数是 **16 位符号扩展**：`andi 0xFF` ✓；`andi 0xFFFF` 等于 `& -1`（无效掩码）。
C 后端只在"常量 == 符号扩展(低 16 位)"时才发立即数形式，否则退回
`lui/addi` 造常量再 `and/or/xor`（`v & 0xFFFF` 就是这条路）。

```
✅ ① mcode_srcs/0A-andi, 0B-ori, 0C-xori   新增
✅ ② data/mcode_init.hex / oem.hex         重新生成 — 83 字 / 47 条指令
✅ ③ 汇编器                                OPCODE_ANDI/ORI/XORI = 0x0A/0x0B/0x0C，计数 45→48
✅ ④ qbe 后端 emit.c                       常量逻辑改发立即数形式；Oextub 改 andi 0xFF
✅ ⑤ c_ops_probe.c / c_ops_tb.v / run_c_ops.sh  新增 3 项（27 个结果字，28 PASS）
✅ ⑥ 文档                                 OPCODES / assembly_syntax / abi
```

验证（仿真）：`run.sh` PASS；`run_c_ops.sh` **28 PASS / 0 FAIL**（asm 里
andi/ori/xori 各出现、数值全对）。**没跑综合/上板** —— 板上要生效必须重新
综合（微码 BSRAM 内容变了）。

## 本次(2026-10-18) li/I 型立即数越界从静默截断改成报错

历史：`li` 是预处理伪指令（展开成 `addi $r, r0, $i`），而 parser 里三个
16 位立即数入口都是 `(int16_t)tok->value.imm_val` 直接强转，越界值被
**静默截断 + 符号扩展**：

```
li  r7, 65535    -> addi r7, r0, -1      （掩码失效）
li  r9, 70000    -> addi r9, r0, 4464    （只留低 16 位）
lw  r1, r2, 65536 -> 偏移变成 0
```

汇编"成功"、运行结果不对，是最难查的一类。现在三处入口统一走
`check_imm16()`：范围外直接报错并给提示（0x8000..0xFFFF 写负数）。

覆盖的入口：I 型 ALU（含 li/mv 展开出来的 addi）、load/store 偏移、分支偏移。
`lui`/`auipc` 的 20 位立即数与 CSR 的 12 位偏移这次没动。

验证：
  · 手工：`li 65535` / `li 70000` / `addi 0x8000` / `lw 70000` 全部 exit=1 并报
    "超出 16 位有符号范围"；`li -32768`、`li 32767`、`li -0x1000`、`andi 0xFF`
    照常通过；
  · 全仓库 60 个 .s/.asm 逐个汇编：**0 个**因新检查失败（其余 7 个失败是原有的
    缺符号/上下文问题）；
  · 汇编器测试 113/113（新增 5 项：4 个越界负例 + 1 个边界值正例）；
  · run.sh PASS、run_c_ops 28 PASS / 0 FAIL（C 工具链产物全在范围内）。
