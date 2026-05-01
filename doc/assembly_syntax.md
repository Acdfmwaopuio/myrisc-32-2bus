# MyRISC-32 汇编语法文档

## 目录

1. [概述](#概述)
2. [基本语法](#基本语法)
3. [指令集](#指令集)
4. [伪指令](#伪指令)
5. [操作数格式](#操作数格式)
6. [注释](#注释)
7. [示例](#示例)

---

## 概述

MyRISC-32 是一个 32 位 RISC 架构的汇编器，支持标准的汇编语法和标签引用。

**特性**：
- 32 位地址空间
- 小端序（Little-Endian）
- 所有指令长度固定为 4 字节
- 支持标签和符号表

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

**示例**：
```asm
main:
    addi r1, r0, 10

loop:
    add r2, r1, r0
```

### 命名规则

- **标签名**：字母开头，可包含字母、数字、下划线
- **寄存器**：`r0` - `r15`
- **立即数**：十进制、十六进制 (`0x`)、二进制 (`0b`)、八进制 (`0o`)

---

## 指令集

### 算术指令

| 助记符 | 格式 | 说明 | 类型 |
|--------|------|------|------|
| `addi` | `addi rd, rs1, imm16` | rd = rs1 + sext(imm16) | I-type |
| `add`  | `add rd, rs1, rs2`    | rd = rs1 + rs2          | R-type |

**示例**：
```asm
addi r1, r0, 100      ; r1 = 0 + 100
addi r2, r0, 0xFF     ; r2 = 0 + 255
add  r3, r1, r2       ; r3 = r1 + r2
```

### 访存指令

| 助记符 | 格式 | 说明 | 类型 |
|--------|------|------|------|
| `lw`   | `lw rd, rs1, imm16`  | rd = mem[rs1 + sext(imm16)] | I-type |
| `sw`   | `sw rs1, rs2, imm16` | mem[rs1 + sext(imm16)] = rs2 | SW-type |

**示例**：
```asm
lw r1, r0, 0x1000     ; r1 = mem[0x1000]
sw r2, r1, 0x1004     ; mem[0x1004] = r1
```

### 控制流指令

| 助记符 | 格式 | 说明 | 类型 |
|--------|------|------|------|
| `beq`  | `beq rs1, rs2, offset` | if (rs1 == rs2) pc += offset | SW-type |

**示例**：
```asm
beq r1, r0, @end      ; if (r1 == 0) goto end
beq r1, r2, 16        ; if (r1 == r2) pc += 16
```

---

## 伪指令

### `.org`

设置下一条指令/数据的起始地址。

**语法**：
```asm
.org address
```

**参数**：
- `address`：32 位地址（十进制、十六进制、二进制）

**示例**：
```asm
.org 0x00000000       ; 从地址 0 开始
.org 0x80000000       ; 从地址 0x80000000 开始
.org 0x1000           ; 从地址 0x1000 开始
```

---

## 操作数格式

### 立即数 (Immediate)

支持多种进制表示：

| 格式 | 示例 | 说明 |
|------|------|------|
| 十进制 | `100`, `-50` | 普通整数 |
| 十六进制 | `0x1000`, `0xFF` | 前缀 `0x` |
| 二进制 | `0b1010`, `0b11110000` | 前缀 `0b` |
| 八进制 | `0o777`, `0o123` | 前缀 `0o` |

**范围**：16 位有符号整数 (-32768 ~ 32767)

### 标签引用 (Label Reference)

有两种引用标签的方式：

#### 1. 字面量 `label`（绝对地址）

直接使用标签的绝对地址作为立即数。

**适用指令**：`addi`, `lw`, `sw`

```asm
addi r1, r0, data     ; r1 = data 的绝对地址
lw r2, r0, buffer     ; r2 = mem[buffer 的绝对地址]
sw r3, r0, output     ; mem[output 的绝对地址] = r3
```

#### 2. `@label`（相对 PC 偏移）

计算相对于当前 PC 的偏移量：`offset = label_addr - (pc + 4)`

**适用指令**：`addi`, `lw`, `sw`, `beq`

```asm
addi r1, r0, @target  ; r1 = target - (pc + 4)
beq r1, r0, @end      ; if (r1 == 0) pc += (end - (pc + 4))
lw r2, r0, @data      ; r2 = mem[pc + 4 + (data - (pc + 4))]
```

**注意**：`beq` 指令**必须**使用 `@label` 或立即数（都是相对偏移），不能使用字面量标签。

---

## 注释

### 单行注释

使用 `//`：

```asm
addi r1, r0, 10    // 这是注释
```

### 多行注释

使用 `/* */`：

```asm
/*
这是多行注释
可以跨越多行
*/
addi r1, r0, 10
```

---

## 示例

### 示例 1：基本程序

```asm
.org 0x00000000
main:
    addi r1, r0, 10       ; r1 = 10
    addi r2, r0, 20       ; r2 = 20
    add  r3, r1, r2       ; r3 = r1 + r2 = 30
    
.org 0x00000100
end:
    beq r0, r0, @end      ; 无限循环
```

### 示例 2：内存访问

```asm
.org 0x00000000
start:
    lw r1, r0, @data      ; r1 = mem[data] (相对寻址)
    addi r2, r0, data     ; r2 = data 的绝对地址
    sw r1, r0, @result    ; mem[result] = r1
    beq r0, r0, @start    ; 跳转回 start

.org 0x00000100
data:
    .word 0x1234          ; 数据（伪指令，需额外支持）

.org 0x00000200
result:
    .word 0x0000
```

### 示例 3：条件分支

```asm
.org 0x00000000
main:
    addi r1, r0, 5        ; 计数器 = 5
loop:
    addi r1, r1, -1       ; 计数器--
    beq r1, r0, @end      ; if (计数器 == 0) goto end
    beq r0, r0, @loop     ; 无条件跳转回 loop
end:
    addi r0, r0, 0        ; NOP
```

### 示例 4：高位地址

```asm
.org 0x80000000           ; 内核空间
kernel_entry:
    addi r1, r0, 0x1000

.org 0xC0000000           ; 设备内存
device_reg:
    lw r2, r0, 0x0000     ; 读取设备寄存器
```

---

## 附录

### 指令编码格式

#### R-type (add)
```
31              20 15 11 7              0
+------------------+--+--+---------------+
| opcode (8)       |rs2|rs1| rd (4)      |
+------------------+--+--+---------------+
```

#### I-type (addi, lw)
```
31              20 15 11 7              0
+------------------+--+--+---------------+
| simm16 (16)      |rs1|rd | opcode (8)  |
+------------------+--+--+---------------+
```

#### SW-type (sw, beq)
```
31       20 15 11 7 3              0
+-----------+--+--+-------------------+
| simm_lo12 |rs2|rs1| simm_hi4 |opcode|
+-----------+--+--+-------------------+
```

### Opcode 表

| 助记符 | Opcode (Hex) | 类型 |
|--------|--------------|------|
| `nop`  | 0x00         | - |
| `addi` | 0x01         | I-type |
| `add`  | 0x11         | R-type |
| `beq`  | 0x21         | SW-type |
| `lw`   | 0x31         | I-type |
| `sw`   | 0x41         | SW-type |

---

**文档版本**: 1.0  
**最后更新**: 2026-04-18
