# MyRISC-32 Opcode 定义

**权威来源**（以此为准）：

- Opcode 枚举定义：`tools/assembler/src/instruct_def.h`
- Opcode → 指令名映射：`tools/assembler/src/instruct_def.c`

汇编器是 opcode 定义的单一权威。所有指令的编码格式、操作数数量、语义类型均由汇编器源码决定。

## 速查：当前已分配的 opcode

| 值 | 指令 | 语义类型 | 编码格式 |
|----|------|---------|---------|
| 0x00 | nop | ZERO | — |
| 0x01 | addi | ALU_I | I-type |
| 0x02 | shli | ALU_I | I-type |
| 0x03 | roli | ALU_I | I-type |
| 0x04 | subi | ALU_I | I-type |
| 0x05 | lui | ALU_I | I-type |
| **0x06** | **muliu** | **ALU_I** | **I-type** |
| **0x07** | **diviu** | **ALU_I** | **I-type** |
| **0x08** | **remiu** | **ALU_I** | **I-type** |
| 0x11 | add | ALU_R | R-type |
| 0x12 | cmp | ALU_R | R-type |
| 0x13 | and | ALU_R | R-type |
| 0x14 | or | ALU_R | R-type |
| 0x15 | shl | ALU_R | R-type |
| 0x16 | rol | ALU_R | R-type |
| 0x17 | sub | ALU_R | R-type |
| 0x18 | xor | ALU_R | R-type |
| 0x19 | nor | ALU_R | R-type |
| 0x1A | cmpu | ALU_R | R-type |
| **0x1B** | **mulu** | **ALU_R** | **R-type** |
| **0x1C** | **divu** | **ALU_R** | **R-type** |
| **0x1D** | **remu** | **ALU_R** | **R-type** |
| 0x1F | not | SPECIAL | R-type |
| 0x20 | jalr | JUMP | I-type |
| 0x21 | beq | BRANCH | SW-type |
| 0x22 | bneq | BRANCH | SW-type |
| 0x23 | bgt | BRANCH | SW-type |
| 0x24 | blt | BRANCH | SW-type |
| 0x25 | bge | BRANCH | SW-type |
| 0x26 | ble | BRANCH | SW-type |
| 0x2F | jal | JUMP | I-type |
| 0x31 | lw | LOAD | I-type |
| 0x32 | lb | LOAD | I-type |
| 0x41 | sw | STORE | SW-type |
| 0x42 | sb | STORE | SW-type |
| 0x50 | iret | ZERO | — |
| 0xFE | unknown | NONE | — |

**粗体** = 本次新增。
