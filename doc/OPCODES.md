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
| 0x04 | subi | ALU_I | I-type | 3 | |
| 0x05 | lui | LUI | I-type | 2 | 唯一 2 操作数的 I-type |
| 0x06 | muliu | ALU_I | I-type | 3 | |
| 0x07 | diviu | ALU_I | I-type | 3 | |
| 0x08 | remiu | ALU_I | I-type | 3 | |
| 0x09 | auipc | AUIPC | I-type | 2 | `rd = CUR_PC + (imm20<<12)`；PC 相对取址，编码与 `lui` 逐位同形 |
| 0x0A | andi | ALU_I | I-type | 3 | `rd = rs1 & sximm16`（复用 ALU 的 AND，微码 0A-andi） |
| 0x0B | ori | ALU_I | I-type | 3 | `rd = rs1 \| sximm16` |
| 0x0C | xori | ALU_I | I-type | 3 | `rd = rs1 ^ sximm16` |
| 0x11 | add | ALU_R | R-type | 3 | |
| 0x12 | cmp | ALU_R | R-type | 3 | |
| 0x13 | and | ALU_R | R-type | 3 | |
| 0x14 | or | ALU_R | R-type | 3 | |
| 0x15 | shl | ALU_R | R-type | 3 | 别名 `shr` |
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
| 0x19 | srai | ALU_I | I-type | 3 | 算术右移，立即数移位量取低 5 位（ALU `OP_SRA`） |
| 0x1E | sra | ALU_R | R-type | 3 | 算术右移，寄存器移位量（ALU `OP_SRA`） |
| 0x31 | lw | LOAD | I-type | 3 | |
| 0x32 | lbu | LOAD | I-type | 3 | **原 `lb` 改名，语义/编码不变**：字节零扩展 |
| 0x33 | lb | LOAD | I-type | 3 | 字节符号扩展（ALU `OP_SEXT8`） |
| 0x34 | lhu | LOAD | I-type | 3 | 半字零扩展 |
| 0x35 | lh | LOAD | I-type | 3 | 半字符号扩展（ALU `OP_SEXT16`） |
| 0x41 | sw | STORE | SW-type | 3 | |
| 0x42 | sb | STORE | SW-type | 3 | |
| 0x43 | sh | STORE | SW-type | 3 | 半字写（低 16 位） |
| 0x36 | sextb | SPECIAL | R-type | 2 | 8→32 符号扩展（ALU `OP_SEXT8`），rs2 固定 0 |
| 0x37 | sexth | SPECIAL | R-type | 2 | 16→32 符号扩展（ALU `OP_SEXT16`），rs2 固定 0 |
| 0x50 | iret | ZERO | — | 0 | |
| 0x52 | csrr | CSRR | CSR | 3 | 读 CSR：`rd = csr[R[rs2] + sext12(offset)]` |
| 0x53 | csrrw | CSRRW | CSR | 4 | 读写 CSR：`rd = csr[a]`，`csr[a] = R[rs1]`（`a = R[rs2] + sext12(offset)`）|
| 0xFE | unknown | NONE | — | 0 | 非指令，lexer 用于表示"未找到" |

## 说明

- **`0x03` / `0x16` 现在空着**：原来是 `roli` / `rol`（循环左移）。2026-10-18
  ALU 操作码从 5 bit 收回 4 bit 时删掉了 `GROL` 码，这两条指令一并删除
  （C 后端从不生成 rotate；测试里的用例已换成 `srai`/`sra`）。回收的码位给
  `SEXT8`(8) / `SEXT16`(13)，见 `rtl-design/alu.v` 头注释。
- `nor` 占用 `0x1F`（原 `not` 的槽位），微码见
  `tools/mcode_processor/mcode_srcs/1F-nor`；`0x19` 现在是 `srai`。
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

  > 日常写汇编/看后端输出时不会直接看到这两行：汇编器有伪指令
  > `la rd, sym`（= 这一对，**PC 相对/PIC**），qbe 的 C 后端取符号地址
  > 就发 `la`。绝对地址用 `lla rd, sym`（= `lui`+`addi` 那对，**位置相关**，
  > 只用于写死的绝对地址）。见 `preprocessor.c` 的 `pseudo_table`。
- `not` 是**伪指令**，不占 opcode：预处理器把它展开为 `nor rd, rs1, r0`，
  见 `tools/assembler/src/preprocessor.c` 的 `pseudo_table`。
- `shri` / `shr` 分别是 `shli` / `shl` 的别名，见 `tools/assembler/src/lexer.c` 的
  `lookup_insn()`，不占用额外 opcode。
- **CSR 家族**（`0x52`/`0x53`，2026-10-10 加）。目前只实现了 **CSR 0 = `CTX`**
  （寄存器组号，5 位），它同时是 regf 的 BSRAM 地址高位。

  ```asm
        csrr  rd, rs2, offset        # rd = csr[R[rs2] + sext12(offset)]
        csrrw rd, rs1, rs2, offset   # rd = csr[a];  csr[a] = R[rs1]
                                     #   a = R[rs2] + sext12(offset)
  ```

  **CSR 号不是立即数，是算出来的** —— 和 `addi`/`lw`/`sw` 同一套 `rs2 + offset`
  寻址。`rs2 = r0` 时 R[0] 硬恒为 0，就退化成"纯立即数号"，所以不需要单独的
  立即数变体。`offset` 是**有符号 12 位**（`-1` 就是"上一个号"）。

  实现要点：
  1. **编码**：`opcode[7:0] | rd[11:8] | rs1[15:12] | rs2[19:16] | off12[31:20]`。
     反汇编只能把 `rs2` 和 `offset` 都摆出来 —— 号是运行时算的，静态看不出是哪个。
  2. **微码各两个字**（`mcode_srcs/52-csrr`、`53-csrrw`）：第一拍算号存
     `data_temp[0]`，第二拍读/写。为什么不分一拍？`alu_operate` 一个字只有
     一个值，没法同拍既用 ALU 做加法、又把 CSR 读出来的数据直通到 `rd`。
     复用 ALU 让每拍的逻辑长度都不超过现有最长路径（实测 fmax 60.05 MHz、
     余量≈0）。代价是每次访问多一拍 —— 一次上下文切换 ≈170 拍里 3 次 ≈ 2%。
  3. **控制字 bit 31 = `csr_we`：1 = 写，0 = 读。** 读那一侧不由它选通 ——
     把总线选到 14 号源（`abus_sel_csr`）就是读。
  4. `abus_sel`/`bbus_sel` 的 14、15 是**仅剩的两个空位**，被这条机制占掉了
     （14 = `csr_rdata` CSR 读口；15 = `simm12` = `instr[31:20]` 的独立有符号
     12 位）。14 是通用的内部寄存器读口，15 是通用的 12 位立即数 —— 两项都不
     专属 CSR，以后别的指令可以直接复用；但**再想开新的总线源就没有位置了**。
  5. **`rd == rs1` 时 `csrrw` 对 `CTX` 是一次原子交换**：写进 `rd` 的值落在写口
     地址 `{旧 ctx, rd}` 上（BSRAM 在时钟沿上采到的是沿前的地址），而 `ctx` 取
     的是**旧组**的 `R[rs1]`。一条指令完成"存旧组号 + 装新组号"。
  6. **越界号读 0，不报错也不回绕提示**：号是算出来的，汇编器不做合法性检查。
     `default` 必须返回 0 而不是 x —— 读 x 会把 `rd` 写成未知态，然后以完全
     无关的形式在几百拍之后炸掉。
  7. **还没搬进来的**：`EPC`（`iret_addr`，现在在 `intr_ctrl` 的 MMIO `0x3E0`）
     和 `ENTRY`（`isr_entry`）。搬它们是一次断代（要动 `intr_ctrl` 的 MMIO
     入口和 `dbg_idx 0x18`），等 CSR 表长到 3–4 项时统一做。
  8. **`csrrs`/`csrrc`（原子置位/清位）没做**。它们唯一的真实用户是"开/关中断"
     那类 `csrrs STATUS, IE`，而中断使能现在**不打算 CSR 化**（`isr_global_en` /
     `iret_glb_en` 那套"立即 vs 延期"是控制器耦合的，搬进 CSR 一个字都不会少）。
     另一个用途"非破坏性读"已经被 `csrr` 覆盖。触发条件：`STATUS` 真的变成 CSR。

  **CSR 15 = 调试控制台**（2026-10-19 加，仅在带 `-D DBG` 的比特流里有意义，
  见 `doc/debug-system-design.md` §3.8）：读 bit0 = "可以再写一个字符"，写低 8 位
  = 送一个字符给调试主机。**CPU 侧不实现这个号**（读回 0、写忽略），值来自
  `tops/dbg/dbg.v` 的 `con_ready`；DM 从指令侧 CSR 写的侧带线上捞字符。
  所以这一窗在非 DBG 比特流里仍然是"越界号读 0"，逻辑一行为都不变。

  回归：`bash test-instr/autotest/run_csr.sh`（19 项，直接读寄存器堆本体
  `mem[组号*16+寄存器号]` 并比对 `ctx_r` 的实际跳转轨迹）。
- 表中未列出的 opcode 均为未定义（`g_insn_records` 中为 `{NULL, INSN_SEM_NONE}`）。
- 本表需与 `instruct_def.c` 的 `g_insn_records` / `g_insn_sem` 保持一致；
  新增或修改指令时请同步更新本文件。
