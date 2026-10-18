# MyRISC-32 汇编语法文档

## 目录

1. [概述](#概述)
2. [基本语法](#基本语法)
3. [寄存器与 ABI 命名](#寄存器与-abi-命名)
4. [指令集](#指令集)
5. [伪指令](#伪指令)
6. [预处理器](#预处理器)
7. [操作数格式](#操作数格式)
8. [注释](#注释)
9. [示例](#示例)

---

## 概述

MyRISC-32 是一个 32 位 RISC 架构的汇编器，支持标准的汇编语法和标签引用。

**特性**：
- 32 位地址空间
- 小端序（Little-Endian）
- 所有指令长度固定为 4 字节
- 支持标签和符号表
- ABI 寄存器别名
- 伪指令自动展开
- C 风格预处理器（`#include`, `#define`, 条件编译）

---

## 基本语法

### 指令格式

```asm
mnemonic operand1, operand2, operand3
```

- 助记符和 operands 之间用空格分隔
- 多个 operands 之间用逗号分隔
- 每行一条指令

### 标签定义

```asm
label_name:
    instruction
```

- 标签名后跟冒号 `:`
- 标签定义在单独的行
- 标签名区分大小写
- 指令名也可用作标签（如 `add:`, `sub:`）

**示例**：
```asm
main:
    addi ra, zero, 10

loop:
    add r1, a0, zero
```

### 命名规则

- **标签名**：字母开头，可包含字母、数字、下划线
- **寄存器**：`r0`–`r15` 或 ABI 别名（见下节）
- **立即数**：十进制、十六进制 (`0x`)、二进制 (`0b`)、八进制 (`0o`)、负整数

---

## 寄存器与 ABI 命名

MyRISC-32 提供 16 个通用寄存器（`r0`–`r15`），除 `r0` 恒为 `0`（读取时）外，其余均为通用。

使用 ABI 名称比 `rN` 更易读。两者可混合使用，汇编器自动识别。

| ABI 名 | 物理寄存器 | 用途 |
|--------|-----------|------|
| `zero` | `r0` | 恒为 0 |
| `ra`   | `r1` | 返回地址 |
| `sp`   | `r2` | 栈指针 |
| `gp`   | `r3` | 全局指针 |
| `a0`   | `r4` | 函数参数 / 返回值 |
| `a1`   | `r5` | 函数参数 / 返回值 |
| `a2`   | `r6` | 函数参数 |
| `a3`   | `r7` | 函数参数 |
| `t0`   | `r8` | 临时寄存器 |
| `t1`   | `r9` | 临时寄存器 |
| `t2`   | `r10` | 临时寄存器 |
| `t3`   | `r11` | 临时寄存器 |
| `s0`   | `r12` | 被调用者保存 |
| `s1`   | `r13` | 被调用者保存 |
| `s2`   | `r14` | 被调用者保存 |
| `tp`   | `r15` | 线程指针 |

**示例**（以下写法等价）：

```asm
# rN 格式
addi r1, r2, -16
lw   r4, 0x1000(r0)
add  r1, r4, r5

# ABI 别名格式（推荐）
addi ra, sp, -16
lw   a0, 0x1000(zero)
add  ra, a0, a1

# 混用
addi ra, r2, -16
```

---

## 指令集

### 算术指令

| 助记符 | 格式 | 说明 | 类型 |
|--------|------|------|------|
| `addi` | `addi rd, rs1, imm16` | rd = rs1 + sext(imm16) | I-type |
| `subi` | `subi rd, rs1, imm16` | rd = rs1 - sext(imm16) | I-type |
| `andi` | `andi rd, rs1, imm16` | rd = rs1 & sext(imm16)（⚠ 立即数符号扩展） | I-type |
| `ori`  | `ori rd, rs1, imm16`  | rd = rs1 \| sext(imm16) | I-type |
| `xori` | `xori rd, rs1, imm16` | rd = rs1 ^ sext(imm16) | I-type |
| `shli` | `shli rd, rs1, imm16` | rd = rs1 << (imm16[4:0]) | I-type |
| `srai` | `srai rd, rs1, imm16` | rd = rs1 >>> (imm16[4:0])（算术右移；0x03 原为 roli，已删） | I-type |
| `lui`  | `lui rd, imm20` / `lui rd, label` | rd = imm20 << 12（绝对地址的高 20 位，配 `addi rd, rd, label`） | I-type |
| `auipc`| `auipc rd, imm20` / `auipc rd, @label` | rd = **本条指令地址** + (imm20 << 12)；PC 相对取址（`@label` 形式要配一条 `addi`，见「操作数格式」§3） | I-type |
| `add`  | `add rd, rs1, rs2` | rd = rs1 + rs2 | R-type |
| `sub`  | `sub rd, rs1, rs2` | rd = rs1 - rs2 | R-type |
| `shl`  | `shl rd, rs1, rs2` | rd = rs1 << rs2[4:0] (方向由 rs2[5] 决定) | R-type |
| `sra`  | `sra rd, rs1, rs2` | rd = rs1 >>> rs2[4:0]（算术右移；0x16 原为 rol，已删） | R-type |
| `and`  | `and rd, rs1, rs2` | rd = rs1 & rs2 | R-type |
| `or`   | `or rd, rs1, rs2` | rd = rs1 \| rs2 | R-type |
| `nor`  | `nor rd, rs1, rs2` | rd = ~(rs1 \| rs2) | R-type |
| `xor`  | `xor rd, rs1, rs2` | rd = rs1 ^ rs2 | R-type |
| `not`  | `not rd, rs1` | rd = ~rs1（伪指令，展开为 `nor rd, rs1, r0`） | 伪指令 |
| `cmp`  | `cmp rd, rs1, rs2` | rd = (rs1 < rs2) ? 1 : 0 (有符号) | R-type |
| `cmpu` | `cmpu rd, rs1, rs2` | rd = (rs1 < rs2) ? 1 : 0 (无符号) | R-type |

**示例**：
```asm
addi a0, zero, 100      ; a0 = 0 + 100
addi a1, zero, 0xFF     ; a1 = 255
add  a0, a0, a1         ; a0 = a0 + a1
shli a0, a0, 2          ; a0 <<= 2
sra  a0, a0, t0         ; a0 >>>= t0[4:0]（算术右移）
```

### 符号扩展 / 算术右移

| 助记符 | 格式 | 说明 |
|---|---|---|
| `sextb` | `sextb rd, rs1` | rd = 符号扩展(rs1 低 8 位) |
| `sexth` | `sexth rd, rs1` | rd = 符号扩展(rs1 低 16 位) |
| `srai`  | `srai rd, rs1, imm16` | 算术右移，立即数（取低 5 位） |
| `sra`   | `sra rd, rs1, rs2` | 算术右移，寄存器移位量（取低 5 位） |

### 访存指令

| 助记符 | 格式 | 说明 | 类型 |
|--------|------|------|------|
| `lw`   | `lw rd, imm16(rs1)` | rd = mem[rs1 + sext(imm16)] | I-type |
| `sw`   | `sw rs2, imm16(rs1)` | mem[rs1 + sext(imm16)] = rs2 | SW-type |
| `lbu`  | `lbu rd, imm16(rs1)` | 读字节，零扩展（0x00..0xFF） | I-type |
| `lb`   | `lb rd, imm16(rs1)` | 读字节，符号扩展（0x80..0xFF → 0xFFFFFFxx） | I-type |
| `lhu`  | `lhu rd, imm16(rs1)` | 读半字，零扩展（0x0000..0xFFFF） | I-type |
| `lh`   | `lh rd, imm16(rs1)` | 读半字，符号扩展（0x8000..0xFFFF → 0xFFFFxxxx） | I-type |
| `sb`   | `sb rs2, imm16(rs1)` | 同 `sw`，按字节 | SW-type |
| `sh`   | `sh rs2, imm16(rs1)` | 同 `sw`，按半字 | SW-type |

偏移量写成 `imm(基址)`（RISC-V 风格）；也接受旧的 3 操作数写法
`lw rd, rs1, imm16` / `sw rs1, rs2, imm16`（**注意旧写法里 `sw` 是基址在前**，
与本文表格的 `sw rs2, imm16(rs1)` 顺序相反）。反汇编统一输出 RISC-V 风格。

**示例**：
```asm
lw a0, 0x1000(zero)     ; a0 = mem[0x1000]
sw a0, 0(sp)            ; mem[sp + 0] = a0
sw t0, -4(sp)           ; mem[sp - 4] = t0（栈操作）
lbu a1, 0(a0)           ; a1 = 零扩展字节（unsigned char）
lb  a1, 0(a0)           ; a1 = 符号扩展字节（signed char）
lh  a1, 0(a0)           ; a1 = 符号扩展半字（short）
sh  a1, 0(a0)           ; mem[a0] = a1 的低 16 位
```

### 控制流指令

| 助记符 | 格式 | 说明 | 类型 |
|--------|------|------|------|
| `jal`  | `jal rd, rs1, offset` | rd = pc + 4, **pc += offset**（PC 相对，rs1 不用） | I-type |
| `jalr` | `jalr rd, rs1, offset` | rd = pc + 4, pc = rs1 + sext(offset) | I-type |
| `beq`  | `beq rs1, rs2, offset` | if (rs1 == rs2) pc += offset | SW-type |
| `bneq` | `bneq rs1, rs2, offset` | if (rs1 != rs2) pc += offset | SW-type |
| `bgt`  | `bgt rs1, rs2, offset` | if (rs1 > rs2) pc += offset (有符号) | SW-type |
| `bge`  | `bge rs1, rs2, offset` | if (rs1 >= rs2) pc += offset (有符号) | SW-type |
| `blt`  | `blt rs1, rs2, offset` | if (rs1 < rs2) pc += offset (有符号) | SW-type |
| `ble`  | `ble rs1, rs2, offset` | if (rs1 <= rs2) pc += offset (有符号) | SW-type |
| `iret` | `iret` | 从中断返回 | 特殊 |
| `csrr` | `csrr rd, rs2, offset` | `rd = csr[R[rs2] + sext(offset)]` | CSR |
| `csrrw` | `csrrw rd, rs1, rs2, offset` | `rd = csr[a]`；`csr[a] = R[rs1]`（`a = R[rs2] + sext(offset)`）| CSR |

**示例**：
```asm
jal  ra, zero, @func    ; 调用 func（ra = 返回地址）—— **PC 相对，用它**
jalr ra, t0, 0          ; 间接调用：跳到 t0 里的地址（jalr 的基址是**寄存器**）
jalr zero, ra, 0        ; 返回（= 伪指令 `ret`）
beq  a0, zero, @exit    ; if (a0 == 0) goto exit
bneq t0, zero, @loop    ; if (t0 != 0) goto loop
```

> ⚠ `jalr` 的 `@label` 是**陷阱**：`@label` 回填的是 PC 相对偏移 `S − P`，
> 而 `jalr` 的语义是 `PC = rs1 + imm`（基址是寄存器）。写 `jalr ra, zero, @func`
> 得到的是 `PC = 0 + (func − 本条地址)`，**调用点不在地址 0 时必然跳错**。
> 要跳 `@label` 就用 `jal`（PC 相对），要间接跳转就先把地址装进寄存器。
> 历史：`call` 伪指令 2026-10-02 之前正是这么展开的（见
> `tools/assembler/src/preprocessor.c` 里 `call` 那条的说明）。

### 特殊指令

| 助记符 | 格式 | 说明 | 类型 |
|--------|------|------|------|
| `nop`  | `nop` | 空操作（编码为全 0） | — |

---

## 伪指令

伪指令在汇编时自动展开为一条或多条真实指令，对编程者透明。

### 寄存器伪指令

| 伪指令 | 格式 | 展开结果 |
|--------|------|----------|
| `mv`   | `mv rd, rs` | `addi rd, rs, 0` |
| `li`   | `li rd, imm` | `addi rd, zero, imm` |
| `not`  | `not rd, rs` | `nor rd, rs, r0` |

**示例**：
```asm
mv  a0, t0           →  addi a0, t0, 0
li  s0, 0x8000       →  addi s0, zero, 0x8000
not a0, t0           →  nor a0, t0, r0
```

### 取地址伪指令（la / lla）

| 伪指令 | 格式 | 展开结果 | 语义 |
|--------|------|----------|------|
| `la`  | `la rd, label`  | `auipc rd, @label` + `addi rd, rd, @label` | **PC 相对（PIC）**：镜像换加载地址也成立。取**符号地址**一律用它 |
| `lla` | `lla rd, label` | `lui rd, label` + `addi rd, rd, label` | **绝对地址（位置相关）**：链接期定死，只用于写死/必须固定的绝对地址 |

**示例**：
```asm
la  a0, g_var        →  auipc a0, @g_var ; addi a0, a0, @g_var   ; PIC
lla a0, g_var        →  lui   a0, g_var  ; addi a0, a0, g_var    ; 绝对地址
la  a0, buf+4        →  两行都带 +4（rd = &buf + 4）
```

规则与注意事项：

- 标签**不写 `@`**：`@` 是"PC 相对"的内部记号，伪指令展开时自己加。
  `la rd, @sym` / `lla rd, @sym` 会被下一层解析**直接报错**，不会静默变成别的语义。
- `la` 展开的两条必须相邻、且符号与 addend 相同 —— 伪指令保证这一点；
  手写 `auipc` + `addi` 那对时由链接器硬校验（见「操作数格式」§3）。
- **选哪个**：取符号地址（全局量、函数指针）用 `la`。只有确实要固定绝对地址
  （位置相关，比如必须按物理地址访问的东西）才用 `lla` —— 镜像换加载地址后
  `lla` 取到的还是老地方，而北桥对未译码地址"静默成功"，用错会**静默读错数据**。
  `qbe` 的 C 后端生成的符号地址一律是 `la`。

### 上下文（寄存器组）伪指令

`CTX` 是 **CSR 0**（见 `doc/OPCODES.md` 的 CSR 家族）。这三条只是 `csrr`/`csrrw`
的可读别名 —— 纯文本展开，不占 opcode、不占微码。

| 伪指令 | 格式 | 展开结果 | 作用 |
|--------|------|----------|------|
| `swctx`  | `swctx rs`       | `csrrw r0, rs, r0, 0` | 切到组 `R[rs]`（旧组号丢弃） |
| `xchctx` | `xchctx rd, rs`  | `csrrw rd, rs, r0, 0` | 旧组号 → `rd`，切到组 `R[rs]` |
| `rdctx`  | `rdctx rd`       | `csrr rd, r0, 0`      | `rd` ← 当前组号 |

**示例**：
```asm
swctx t0              →  csrrw r0, t0, r0, 0      ; 切到 R[t0] 那一组
rdctx s0              →  csrr  s0, r0, 0          ; s0 = 当前组号
xchctx t1, t1         →  csrrw t1, t1, r0, 0      ; t1 与当前组号**原子交换**
xchctx t1, t2         →  csrrw t1, t2, r0, 0      ; 旧组号→t1；切到 R[t2]
```

> ⚠ `swctx rs, simm`（`ctx = R[rs] + simm`）这种**带偏移的形式没有**。
> 原因：`csrrw` 的 12 位立即数槽被 CSR **号**占了，写值那一侧没有 `+simm`
> 寻址；而"先 `addi` 再 `swctx`"需要一个临时寄存器 —— 伪指令悄悄改掉一个通用
> 寄存器是不可接受的。真需要偏移就手写：
> ```asm
> addi  t0, t1, -1      ; 上一个窗口
> swctx t0
> ```
> 多给操作数会被汇编器**硬报错**（`伪指令 'swctx' 只接受 1 个操作数，多给了 '5'`），
> 不会静默丢掉 —— 否则 `swctx t1, 5` 会变成"切到 R[t1]"而看不出少了什么。

### 控制流伪指令

| 伪指令 | 格式 | 展开结果 |
|--------|------|----------|
| `ret`  | `ret` | `jalr zero, ra, 0` |
| `jr`   | `jr rs` | `jalr zero, rs, 0` |
| `call` | `call target` | `jal ra, zero, @target` |
| `j`    | `j label` | `jal zero, zero, @label` |
| `beqz` | `beqz rs, label` | `beq rs, zero, @label` |
| `bnez` | `bnez rs, label` | `bneq rs, zero, @label` |

**示例**：
```asm
ret                   →  jalr zero, ra, 0
jr  t0                →  jalr zero, t0, 0
call func             →  jal ra, zero, @func
j   loop              →  jal zero, zero, @loop
beqz a0, exit         →  beq a0, zero, @exit
bnez t0, loop         →  bneq t0, zero, @loop
```

> ⚠ `j` 把 `rd` 和 `rs1` **都**钉死成 `zero`，这不是省字，是为了堵住一个陷阱：
> 本机的 `jal` 语义是 `PC = past_pc + simm32 + R[rs1]`，所以
> `jal rd, r0, @label` 是纯 PC 相对（✅），而 `jal rd, rX, @label` 是
> "PC 相对 **+ 寄存器偏移**"（⚠ 和 `jalr` 的 `@label` 同一类错误）。
> 模板里 rs1 写死成 `zero` 之后占位符只剩一个 `$l`，`j t0, label` 会被
> 汇编器直接拒掉 —— 那个形态根本写不出来。要"PC 相对 + 寄存器偏移"请显式
> 手写 `jal rd, rX, @label`，别指望伪指令。

### 栈操作伪指令

| 伪指令 | 格式 | 展开结果 |
|--------|------|----------|
| `push` | `push rs` | `addi sp, sp, -4` + `sw rs, 0(sp)` |
| `pop`  | `pop rd` | `lw rd, 0(sp)` + `addi sp, sp, 4` |

**示例**：
```asm
push ra               →  addi sp, sp, -4
                          sw ra, 0(sp)
pop  s0               →  lw s0, 0(sp)
                          addi sp, sp, 4
```

### 移位伪指令别名

汇编器保留传统的 `shl`/`shr` 作为移位操作的伪指令别名，自动映射到 `gshl`：

| 汇编写法 | 实际编码 |
|----------|----------|
| `shli rd, rs1, imm` | 编码为 `gshl` (I-type, simm[5]=0) |
| `shri rd, rs1, imm` | 编码为 `gshl` (I-type, simm[5]=1) |
| `shr rd, rs1, rs2` | 编码为 `gshl` (R-type, 方向由 rs2[5] 决定) |

---

## 预处理器

MyRISC-32 汇编器内置了 C 风格的预处理器，支持以下指令：

| 指令 | 语法 | 说明 |
|------|------|------|
| `#include` | `#include "path"` | 包含文件（支持绝对和相对路径） |
| `#define` | `#define NAME value` | 宏定义 |
| `#undef` | `#undef NAME` | 取消宏定义 |
| `#ifdef` | `#ifdef NAME` | 如果宏已定义 |
| `#ifndef` | `#ifndef NAME` | 如果宏未定义 |
| `#else` | `#else` | 条件分支 |
| `#endif` | `#endif` | 条件结束 |
| `#error` | `#error "message"` | 报错终止 |

**示例**：

```asm
#define BASE_ADDR 0x1000
.org BASE_ADDR

#define REG_DST a0
addi REG_DST, zero, 42
```

---

## 段与数据伪指令

### 段

| 伪指令 | 段 |
|---|---|
| `.text` | 代码（`SecText`） |
| `.rodata` | 只读数据 |
| `.data` | 可写数据 |

本汇编器**只有这三个段，没有 `.bss`**。未初始化的全局量由 qbe 的
`emitlnk()` 映射到 `.data` 并显式 `.byte 0` 填充（见 `qbe-1.2/emit.c` 里
`sec[][]` 的说明）。

### 数值数据

| 伪指令 | 宽度 | 说明 |
|---|---|---|
| `.byte v[,v...]` | 1 | 可逗号列表 |
| `.short v[,v...]` | 2 | |
| `.word v[,v...]` | 4 | qbe 给 4 字节初值发这个 |
| `.quad v[,v...]` | 8 | qbe 给 `long long` 全局量发这个 |

一律**小端**。

### 字符串

| 伪指令 | 说明 |
|---|---|
| `.asciz "..."` | 带结尾 NUL |
| `.ascii "..."` | 不带 NUL |

### 对齐

`.align N` 与 `.balign N` **等价**：把段内游标补齐到 N 的倍数（补 0）。
注意 N 是**字节数**，不是 2 的幂 —— `.align 4` 是对齐到 4 字节，不是 16。
（qbe 的 `emitlnk()` 发的是 `.balign`。）

### ⚠ 两条硬规则（2026-10-06 起）

1. **不认识的伪指令一律报错**，不再静默跳过。
   以前未知的 `.directive` 是连操作数一起丢掉的，于是 `.quad`（lexer 里根本
   没登记）一个字节都不发，后面的符号直接顶上来 —— **布局错乱**，而且汇编和
   链接全程无提示。要加新伪指令就在 `lexer.c` 的 `'.xxx'` 分支表里认下来，
   再在 `parser.c` 的两个 pass 里各加一个分支（**两个 pass 必须逐字对应**，
   差一点 pass1 量出的段长就是错的，后面所有符号地址整体偏移）。
2. **数据伪指令里不能写符号**（`.quad sym`）。
   那是数据段里的**绝对**地址，需要数据段重定位（`patch_field` 目前硬要求回填点
   是一条指令），而且它和位置无关代码（PIC）矛盾 —— 真实 RISC-V 靠动态装载器
   搬 `.data.rel.ro`，我们没有装载器。文件作用域的初始化指针
   （`char *tbl[] = {"a"}`）就长这样，汇编期直接拦下来，比运行期读到野指针好查。

`.end` 是**显式认下来**的：只作"到此为止"的标记，不产生字节也不报错。

---

## 操作数格式

### 立即数 (Immediate)

支持多种进制表示和负整数：

| 格式 | 示例 | 说明 |
|------|------|------|
| 十进制 | `100`, `-50` | 普通整数（含负数） |
| 十六进制 | `0x1000`, `0xFF` | 前缀 `0x` |
| 二进制 | `0b1010`, `0b11110000` | 前缀 `0b` |
| 八进制 | `0o777`, `0o123` | 前缀 `0o` |

**范围**：16 位有符号整数 (-32768 ~ 32767)

⚠ **超出范围会直接报错**（2026-10-18 起）。以前是 `(int16_t)` 静默截断，
典型坑：`li r7, 65535` 变成 `addi r7, r0, -1`（掩码失效）；`li r9, 70000`
只留低 16 位变成 4464；`lw r1, r2, 70000` 偏移变 4464。汇编"成功"、运行
结果不对。现在：

```
错误：立即数 65535 超出 16 位有符号范围 [-32768, 32767] (行 1)
      提示：0x8000..0xFFFF 这类位模式请写成负数（如 -1 而不是 0xFFFF）；
            更大的常量请用 lui + addi（或 li 的调用方自行拆）
```

想表达 `0x8000..0xFFFF` 的位模式请写负数（本机立即数是**符号扩展**的）。
`lui` / `auipc` 的 20 位立即数、CSR 的 12 位偏移不走这条检查。

### 标签引用 (Label Reference)

有两种引用标签的方式：

#### 1. 字面量 `label`（绝对地址）

直接使用标签的绝对地址作为立即数。

**适用指令**：`addi`, `lw`, `sw`

```asm
addi a0, zero, data     ; a0 = data 的绝对地址
lw   a1, data(zero)     ; a1 = mem[data 的绝对地址]
sw   a0, data(zero)     ; mem[data 的绝对地址] = a0
```

#### 2. `@label`（相对 PC 偏移）

计算相对于当前 PC 的偏移量：`offset = label_addr - pc`

**适用指令**：`lw`, `sw`, `beq`, `bneq`, `bgt`, `bge`, `blt`, `ble`, `jal`

（**不含 `jalr`**：它的基址是寄存器，`@label` 的 PC 相对偏移在它身上没有意义。）

```asm
call target             ; 伪指令：jal ra, zero, @target
beq  a0, zero, @end     ; if (a0 == 0) goto end
lw   a0, @data(zero)    ; a0 = mem[pc + 4 + (data - (pc + 4))]
```

**注意**：分支指令（`beq` / `bneq` / `bgt` / `blt`）**必须**使用 `@label` 或立即数（只能是相对偏移），不能使用字面量标签。

> ⚠ **`addi` 是个例外**：它的 `@label` 是下面 §3 那对 PC 相对取址的**低位那一半**，
> 不是"加一个 16 位 PC 相对偏移"。单独写 `addi rd, rd, @label`（前面不是 auipc）
> 会在**链接期直接报错**，不会静默算错。

#### 3. `@label` 配对：`auipc` + `addi`（PC 相对取符号地址）

`lui` + `addi` 取的是**绝对**地址（链接期定死）。要让同一份代码放到任何地址都能
跑（PIC），用这一对：

> 日常写汇编**优先用伪指令** `la rd, label`（就是这一对的展开，见「取地址伪指令」）；
> C 后端（qbe）现在也发 `la`。下面写的是它的展开形式，手写时才会直接看到这两行。
> 绝对地址用 `lla rd, label`（`lui` + `addi`），只用于写死的绝对地址。

```asm
        auipc r5, @sym      ; 高 20 位：r5 = 本条地址 + ((sym - 本条地址 + 0x800) >> 12 << 12)
        addi  r5, r5, @sym  ; 低 12 位：补上剩下的（有符号）
                            ; 两条合起来 r5 == &sym，且与加载地址无关
```

三条硬规则：

1. **低位那条必须紧挨着配对的那条 `auipc`** —— 它的基址是**上一条**指令的地址。
   链接器会回看前 4 字节的 opcode 硬校验，不是 `auipc` 就报错；低位出现在段首
   （前面没有字节可回看）同样报错。RISC-V 靠 `%pcrel_lo(1b)` 显式指回去，
   本汇编器没那套语法，用"必须相邻"换掉它。
2. **两行的符号和 `+N`（addend）必须完全一样**。链接器会校验这一条：
   不一致时高 20 位与低 12 位是从**两个不同的地址**算出来的，拼起来是错的，
   而"汇编能过、链接也不报错"，只有跑起来地址才对不上，所以宁可硬报错。
   （一致时 `@sym+4` 两行都写是合法的，`rd` 就是 `&sym + 4`。）
3. 只写 `auipc rd, @label` 不配对也是合法的 —— 但那时 `rd` 只有"4KB 页基址"的
   意义（低 12 位是 0），别当成 `&sym`。

---

## 注释

### 单行注释

使用 `//`：

```asm
addi ra, sp, -16    // 分配栈帧
```

### 多行注释

使用 `/* */`：

```asm
/*
函数：foo
参数：a0 = 输入值
返回：a0 = 结果
*/
```

---

## 示例

### 示例 1：基本程序

```asm
.org 0x00000000
main:
    li   ra, 0x1000         ; 栈指针初始化
    mv   sp, ra
    li   a0, 10             ; a0 = 10
    li   a1, 20             ; a1 = 20
    add  a0, a0, a1         ; a0 = a0 + a1 = 30
    ret                     ; 返回

.end:
    beq zero, zero, @.end   ; 无限循环
```

### 示例 2：函数调用

```asm
.org 0x00000000
main:
    addi sp, sp, -16        ; 分配栈帧
    sw   ra, 0(sp)          ; 保存返回地址

    li   a0, 10
    li   a1, 20
    call add_func           ; 调用 add_func(a0, a1)

    lw   ra, 0(sp)          ; 恢复返回地址
    addi sp, sp, 16         ; 释放栈帧
    ret                     ; 返回

.org 0x00000100
add_func:
    add  a0, a0, a1
    ret

.end:
    beq zero, zero, @.end
```

### 示例 3：条件分支

```asm
.org 0x00000000
main:
    li   a0, 5              ; 计数器 = 5
loop:
    addi a0, a0, -1         ; 计数器--
    bnez a0, @loop          ; if (计数器 != 0) goto loop
    ret
```

### 示例 4：栈操作

```asm
.org 0x00000000
main:
    li   sp, 0x1000         ; 初始化栈指针

    push ra                 ; 保存 ra
    push s0                 ; 保存 s0
    push s1                 ; 保存 s1

    ; ... 函数体 ...

    pop  s1                 ; 恢复 s1
    pop  s0                 ; 恢复 s0
    pop  ra                 ; 恢复 ra
    ret                     ; 返回
```

### 示例 5：硬件操作

```asm
.org 0x80000000             ; 内核空间
    li   s0, 0x10000        ; 外设基址
    li   t0, 0x1918         ; ISR 地址
    sw   t0, 0x20(s0)       ; 配置 exti[0] ISR
    li   t0, 1
    sw   t0, 0x00(s0)       ; 使能全局中断
    sw   t0, 0x04(s0)       ; 使能具体中断
```

---

## 附录

### 指令编码格式

#### R-type (add, sub, and, or, xor, cmp, ..., gshl, sra)
```
31              20 15 11 7              0
+------------------+--+--+---------------+
| opcode (8)       |rs2|rs1| rd (4)      |
+------------------+--+--+---------------+
```

#### I-type (addi, shli, srai, subi, lw, jalr)
```
31              20 15 11 7              0
+------------------+--+--+---------------+
| simm16 (16)      |rs1|rd | opcode (8)  |
+------------------+--+--+---------------+
```

#### SW-type (sw, beq, bneq, bgt, blt)
```
31       20 15 11 7 3              0
+-----------+--+--+-------------------+
| simm_lo12 |rs2|rs1| simm_hi4 |opcode|
+-----------+--+--+-------------------+
```

### Opcode 表

| 助记符 | Opcode (Hex) | 类型 |
|--------|--------------|------|
| `nop`  | 0x00         | 全零 |
| `addi` | 0x01         | I-type |
| `shli` | 0x02         | I-type |
| `subi` | 0x04         | I-type |
| `andi` | 0x0A         | I-type |
| `ori`  | 0x0B         | I-type |
| `xori` | 0x0C         | I-type |
| `add`  | 0x11         | R-type |
| `cmp`  | 0x12         | R-type |
| `and`  | 0x13         | R-type |
| `or`   | 0x14         | R-type |
| `shl`  | 0x15         | R-type |
| `sub`  | 0x17         | R-type |
| `xor`  | 0x18         | R-type |
| `nor`  | 0x1F         | R-type |
| `jalr` | 0x20         | I-type |
| `beq`  | 0x21         | SW-type |
| `bneq` | 0x22         | SW-type |
| `bgt`  | 0x23         | SW-type |
| `bge`  | 0x25         | SW-type |
| `blt`  | 0x24         | SW-type |
| `ble`  | 0x26         | SW-type |
| `lw`   | 0x31         | I-type |
| `sw`   | 0x41         | SW-type |
| `iret` | 0x50         | 特殊 |

---

**文档版本**: 2.0  
**最后更新**: 2026-05-04
