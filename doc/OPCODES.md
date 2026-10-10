# MyRISC-32 Opcode 定义

**权威来源**（以此为准）：

- Opcode 枚举定义：`tools/assembler/src/instruct_def.h`
- Opcode → 指令名映射：`tools/assembler/src/instruct_def.c`

汇编器是 opcode 定义的单一权威。所有指令的编码格式、操作数数量、语义类型均由汇编器源码决定。

## 速查：当前已分配的 opcode

语义类型列对应 `InsnSemantics` 枚举（源码中的 `INSN_SEM_*`，此处省略前缀）。

| 值 | 指令 | 语义类型 | 编码格式 | 操作数 | 备注 |
|----|------|---------|---------|:------:|------|
| 0x00 | nop | ZERO | — | 0 | 伪指令，实际编码为 `addi r0,r0,0`（0x00000001） |
| 0x01 | addi | ALU_I | I-type | 3 | |
| 0x02 | shli | ALU_I | I-type | 3 | 别名 `shri` |
| 0x03 | roli | ALU_I | I-type | 3 | |
| 0x04 | subi | ALU_I | I-type | 3 | |
| 0x05 | lui | LUI | I-type | 2 | 唯一 2 操作数的 I-type |
| 0x06 | muliu | ALU_I | I-type | 3 | |
| 0x07 | diviu | ALU_I | I-type | 3 | |
| 0x08 | remiu | ALU_I | I-type | 3 | |
| 0x09 | auipc | AUIPC | I-type | 2 | `rd = CUR_PC + (imm20<<12)`；PC 相对取址，编码与 `lui` 逐位同形 |
| 0x11 | add | ALU_R | R-type | 3 | |
| 0x12 | cmp | ALU_R | R-type | 3 | |
| 0x13 | and | ALU_R | R-type | 3 | |
| 0x14 | or | ALU_R | R-type | 3 | |
| 0x15 | shl | ALU_R | R-type | 3 | 别名 `shr` |
| 0x16 | rol | ALU_R | R-type | 3 | |
| 0x17 | sub | ALU_R | R-type | 3 | |
| 0x18 | xor | ALU_R | R-type | 3 | |
| 0x1A | cmpu | ALU_R | R-type | 3 | |
| 0x1B | mulu | ALU_R | R-type | 3 | |
| 0x1C | divu | ALU_R | R-type | 3 | |
| 0x1D | remu | ALU_R | R-type | 3 | |
| 0x1F | nor | ALU_R | R-type | 3 | |
| 0x20 | jalr | JUMP | I-type | 3 | |
| 0x21 | beq | BRANCH | SW-type | 3 | |
| 0x22 | bneq | BRANCH | SW-type | 3 | |
| 0x23 | bgt | BRANCH | SW-type | 3 | |
| 0x24 | blt | BRANCH | SW-type | 3 | |
| 0x25 | bge | BRANCH | SW-type | 3 | |
| 0x26 | ble | BRANCH | SW-type | 3 | |
| 0x2F | jal | JUMP | I-type | 3 | |
| 0x31 | lw | LOAD | I-type | 3 | |
| 0x32 | lb | LOAD | I-type | 3 | |
| 0x41 | sw | STORE | SW-type | 3 | |
| 0x42 | sb | STORE | SW-type | 3 | |
| 0x50 | iret | ZERO | — | 0 | |
| 0x51 | swctx | SWCTX | I-type | 2 | 切寄存器组（上下文）：`ctx = (R[rs1] + simm16) & 31`；**没有 rd** |
| 0xFE | unknown | NONE | — | 0 | 非指令，lexer 用于表示"未找到" |

## 说明

- `nor` 占用 `0x1F`（原 `not` 的槽位），微码见
  `tools/mcode_processor/mcode_srcs/1F-nor`；`0x19` 现在已空闲。
- `auipc`（`0x09`，2026-10-06 加）**和 `lui` 编码逐位同形**
  （`opcode[7:0] | rd[11:8] | uimm20[31:12]`），区别只在语义：`lui` 是
  `rd = imm20<<12`，`auipc` 是 `rd = CUR_PC + (imm20<<12)`。
  两点实现上的坑：
  1. `CUR_PC` 取的是**本条指令**的地址，微码走 bus 13 `past_pc`，
     **不是** bus 4 `pc_pointing`（那是下一条取指地址）。判据见
     `mcode_srcs/2F-jal`：返回地址用 `abus_sel_pc`，PC 相对目标用
     `abus_sel_past_pc`。
  2. 汇编器**不复用** `INSN_SEM_LUI`：`lui` 的标签路径发 `REL_HI20`
     （绝对地址，回填时带 `+0x800` 补偿），`auipc` 是 PC 相对，套上会偏
     0x800。所以 auipc 的标签路径单开 `REL_PCREL_HI20`。
  负数偏移靠 32 位加回绕表达：`auipc rd, 0xFFFFF` 即 `rd = CUR_PC - 4096`。
- `auipc` 的**标签形式是一对**，`@` 是 PC 相对的记号：
  ```asm
        auipc r5, @sym      # REL_PCREL_HI20：高 20 位
        addi  r5, r5, @sym  # REL_PCREL_LO12：低 12 位，**必须紧挨着上一行**
  ```
  两条合起来 `r5 == &sym`。链接器对低位那条做三条硬校验（`ldcore.c`）：
  必须紧跟一条 `auipc`、那条 auipc 上必须挂着 `PCREL_HI20`、且两行的
  **符号与 addend 完全一致**。任何一条不满足都直接报错而不是静默算错。
  语法细则见 `doc/assembly_syntax.md` 的「操作数格式」§3；回归见
  `test-instr/autotest/run_auipc.sh` 的 check4/check5。
- `not` 是**伪指令**，不占 opcode：预处理器把它展开为 `nor rd, rs1, r0`，
  见 `tools/assembler/src/preprocessor.c` 的 `pseudo_table`。
- `shri` / `shr` 分别是 `shli` / `shl` 的别名，见 `tools/assembler/src/lexer.c` 的
  `lookup_insn()`，不占用额外 opcode。
- 表中未列出的 opcode 均为未定义（`g_insn_records` 中为 `{NULL, INSN_SEM_NONE}`）。
- `swctx`（`0x51`，2026-10-10 加）切**寄存器组（上下文）**：

  ```asm
        swctx rs1, simm16      # ctx = (R[rs1] + sign_ext(simm16)) & 31
  ```

  它有 3 种写法但只有**一种**编码 —— 因为 `r0` 在**每个组**里都硬恒为 0
  （`regf.v` 的 `we_int` 判的是组内寄存器号，不是拼完的 BSRAM 地址）：

  | 写法 | 含义 |
  |---|---|
  | `swctx r0, N` | 立即数：切到组 `N` |
  | `swctx r5, 0` | 寄存器间接：切到组 `R[5]` |
  | `swctx r5, k` | 相对：从 `R[5]` 起偏 `k` 组（`k` 可为负，`-1` 就是"上一组"） |

  实现要点：
  1. **编码是"没有 rd 的 I-type"**：`opcode[7:0] | rdr=0[11:8] | rs1[15:12]
     | simm16[31:16]`，和 `lw` 的字段布局一样，只是 `rdr` 恒 0 且不发访存。
  2. **微码只有 1 个字**（`mcode_srcs/51-swctx`），控制位 `ctx_we` = bit 31：
     `` `alu_op_add` & `abus_sel_rd1` & `bbus_sel_simm32` & `imm_use_rs2` & ctx_we ``
     它复用 `addi`/`lw` 那套 `rs1 + simm` 寻址，只是结果不写 `data_temp`、
     不发总线，而是**直接落进 `cpu_2bus_ver.v` 的 `ctx_r`**。取的是**组合**的
     `alu_res_comb[4:0]`，所以不需要第二拍。
  3. **越界不报错**：`ctx` 就是 BSRAM 地址的高 5 位，取模 32。`swctx r1, -1`
     和 `swctx r0, 32` 都是合法写法，汇编器**不**做合法性检查。
  4. 硬件代价**零 BSRAM**：一块 SDPX9B 是 512 行 × 9 根地址线，原来只用了
     16 行，`{ctx, 寄存器号}` 是纯拼接、不是 mux。见 `regf.v` 的「上下文维度」。
  5. `ctx` 复位为 0，所以上电一定在组 0。**目前没有任何调试口能读它**
     （`dbg_idx` 的 `0x10-0x1F` 已经满了），要查当前组只能靠软件自己记账。

  回归：`bash test-instr/autotest/run_swctx.sh`（23 项，直接读寄存器堆本体
  `mem[组号*16+寄存器号]` 并比对 `ctx_r` 的实际跳转轨迹）。
- 本表需与 `instruct_def.c` 的 `g_insn_records` / `g_insn_sem` 保持一致；
  新增或修改指令时请同步更新本文件。
