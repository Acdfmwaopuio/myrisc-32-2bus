# MyRISC-32 ABI 规范 (v1.1)

> 本文档描述 **当前 QBE 编译器后端实际生成的代码规范**，非设计草案。

---

## 目录

1. [指令格式](#指令格式)
2. [寄存器约定](#寄存器约定)
3. [栈帧布局](#栈帧布局)
4. [参数传递](#参数传递)
5. [变参函数](#变参函数)
6. [返回值](#返回值)
7. [函数示例](#函数示例)
8. [快速参考](#快速参考)

---

## 指令格式

```
lw  rd, rs1, imm16   ; rd = MEM[rs1 + imm16]（32 位）
lbu rd, rs1, imm16   ; rd = zext(MEM[...])，0x00..0xFF（零扩展字节）
lb  rd, rs1, imm16   ; rd = sext(MEM[...])，0x80..0xFF 扩成 0xFFFFFFxx
lhu rd, rs1, imm16   ; rd = zext(MEM[...])，0x0000..0xFFFF（零扩展半字）
lh  rd, rs1, imm16   ; rd = sext(MEM[...])，0x8000..0xFFFF 扩成 0xFFFFxxxx
sw  rs1, rs2, imm16  ; MEM[rs1 + imm16] = rs2（32 位）
sb  rs1, rs2, imm16  ; MEM[rs1 + imm16] = rs2 的低 8 位
sh  rs1, rs2, imm16  ; MEM[rs1 + imm16] = rs2 的低 16 位
srai rd, rs1, imm16  ; rd = $signed(rs1) >>> (imm16 & 31)（算术右移，立即数）
sra  rd, rs1, rs2    ; rd = $signed(rs1) >>> (rs2 & 31)（算术右移，寄存器）
andi rd, rs1, imm16  ; rd = rs1 & sext(imm16)（逻辑立即数；⚠ imm16 符号扩展）
ori  rd, rs1, imm16  ; rd = rs1 | sext(imm16)
xori rd, rs1, imm16  ; rd = rs1 ^ sext(imm16)
sextb rd, rs1        ; rd = sext8(rs1)
sexth rd, rs1        ; rd = sext16(rs1)
li rd, imm           ; rd = sign_ext(imm16) (汇编器伪指令)
mv rd, rs            ; rd = rs
addi rd, rs, imm12   ; rd = rs + imm12
subi rd, rs, imm12   ; rd = rs - imm12
jalr rd, rs, imm12   ; rd = PC+4; PC = rs + imm12
```

---

## 寄存器约定

| #  | 符号名 | 用途 | 调用方保存 | 被调方保存 |
|----|-------|------|-----------|-----------|
| 0  | `zero` | 硬连线零 | - | - |
| 1  | `ra`   | 返回地址 | — | ✓ (按需存到 sp[4]) |
| 2  | `sp`   | 栈指针 | — | ✓ |
| 3  | `gp`   | 全局指针 | — | ✓ |
| 4  | `a0`   | 参数 1 / 返回值 1 | ✓ | — |
| 5  | `a1`   | 参数 2 / 返回值 2 | ✓ | — |
| 6  | `a2`   | 参数 3 | ✓ | — |
| 7  | `a3`   | 参数 4 | ✓ | — |
| 8  | `t0`   | 临时 | ✓ | — |
| 9  | `t1`   | 临时 | ✓ | — |
| 10 | `t2`   | 临时 | ✓ | — |
| 11 | `t3`   | 临时 | ✓ | — |
| 12 | `s0`   | 帧指针 / 被调方保存 | — | ✓ |
| 13 | `s1`   | 被调方保存 | — | ✓ |
| 14 | `s2`   | 被调方保存 | — | ✓ |
| 15 | `s3`   | 被调方保存 | — | ✓ |

---

## 栈帧布局

### 核心结构

**栈向下生长**（高地址 → 低地址），`sp` 指向已分配帧的**底部**（最低地址）。

### 非变参函数

```
高地址
+----------------------------------+
|  调用者栈帧                        |
+----------------------------------+ ← 入口 sp
|  s0 (帧指针，被调方保存)           | ← sp + 0
+----------------------------------+
|  ra (返回地址)                    | ← sp + 4
+----------------------------------+
|  局部变量 / spill slots           | ← sp + 8+
+----------------------------------+ ← sp = 入口 sp - frame
低地址

s0 = sp  (addi s0, sp, 0)
```

### 变参函数

```
高地址
+----------------------------------+
|  调用者栈帧                        |
+----------------------------------+ ← 入口 sp
|  a0 副本                           | ← sp + 0
+----------------------------------+
|  a1 副本                           | ← sp + 4
+----------------------------------+
|  a2 副本                           | ← sp + 8
+----------------------------------+
|  a3 副本                           | ← sp + 12
+----------------------------------+
|  s0 (帧指针，被调方保存)            | ← sp + 16 (= vsave)
+----------------------------------+
|  ra (返回地址)                     | ← sp + 20
+----------------------------------+
|  callee-saves / 局部变量           | ← sp + 24+
+----------------------------------+
|  a2 spill (从 sp+8 复制)          | ← sp + frame - 8
+----------------------------------+
|  a3 spill (从 sp+12 复制)         | ← sp + frame - 4
+----------------------------------+ ← sp + frame
|  调用者溢出参数 (arg3, arg4, ...)   | ← 在帧外，入口 sp 正方向
+----------------------------------+

s0 = sp + 16  (addi s0, sp, 16)
```

**vsave**：变参函数为 `16`（a0..a3 的 register save 区），非变参为 `0`。

### 帧尺寸计算（emitfn）

```c
vsave = fn->vararg ? 16 : 0;

frame = vsave + 8;           // +8: s0 + ra
frame += 4 * fn->slot;       // 局部变量和 spill slots
if (fn->vararg)
    frame += 8;              // a2/a3 spill 副本
for each callee-save reg:
    frame += 4;
frame = (frame + 3) & ~3;    // 4 字节对齐
```

---

## 参数传递

### 寄存器参数（前 4 个）

| 参数 | 寄存器 | 说明 |
|------|--------|------|
| 第 1 个 | `a0` | 整数或指针 |
| 第 2 个 | `a1` | 整数或指针 |
| 第 3 个 | `a2` | 整数或指针 |
| 第 4 个 | `a3` | 整数或指针 |

### 栈参数（第 5 个起）

**调用方**在 `jal` 前在入口 `sp` 正方向分配空间并填入参数：

```asm
; 实现 func(a, b, c, d, e, f)
    addi a0, x0, 1    ; a0 = a
    addi a1, x0, 2    ; a1 = b
    addi a2, x0, 3    ; a2 = c
    addi a3, x0, 4    ; a3 = d

    subi sp, sp, 8    ; 预留 2 个参数位
    sw   sp, t0, 0    ; arg5 (e) 在 sp+0
    sw   sp, t1, 4    ; arg6 (f) 在 sp+4

    jal  ra, x0, @func ; 调用 func（**PC 相对**：PC = PC + (func - 本条地址)）
                       ; ⚠ 别写 `jalr ra, x0, @func`：jalr 的基址是**寄存器**，
                       ;   那样 PC 会变成 "func - 本条地址"，调用点不在 0 就跳错

    subi sp, sp, -8   ; 释放参数区 (SP += 8)
```

**被调方**通过 `s0` 正偏移访问栈参数。`selpar()` 使用 `SLOT(-s)` 引用参数：

```
对于第 5 个参数: SLOT(-1) → slot(-1) = 4 * 1 = 4 → 在 s0 + 4
对于第 6 个参数: SLOT(-2) → slot(-2) = 4 * 2 = 8 → 在 s0 + 8
```

### slot() 地址映射

```c
slot(s)  =  4 * -s      // s < 0: 调用者参数，s0 正偏移
slot(s)  = -4 * (fn->slot - s)  // s > 0: 局部变量，s0 负偏移
```

`s0` 是基址寄存器。非变参时 `s0 = sp`；变参时 `s0 = sp + 16`。

---

## 变参函数

### 整体流程

1. **Prologue**（emitfn）：
   - 分配完整帧 `addi sp, sp, -frame`
   - 保存 `a0..a3` 到 `sp[0..15]`（register save 区）
   - 保存 `s0` 到 `sp[vsave]`，`ra` 到 `sp[vsave+4]`
   - 设置 `s0 = sp + vsave`（对变参 `vsave=16`）
   - 保存 callee-saved 寄存器
   - **复制 `sp[8]`(a2) 到 `sp[frame-8]`，`sp[12]`(a3) 到 `sp[frame-4]`**

2. **Ovastart 下降**（abi.c）：
   - 估算 `va_list` 偏移（`sp + vsave + 8 + 4*est_slot + callee_sz`）
   - 构建：`ap = sp + offset`

3. **va_arg**（selvaarg）：
   - `val = MEM[ap]`, `ap += 4`

### 具体例子：`__sprintf(char *dst, char *fmt, ...)`

编译器输出 `frame=36`（a0-a3 保存 + s0 + ra + 1 slot + 8 spill 区）：

```
帧布局 (sp → after addi sp, sp, -36):
  sp+0:  a0 (dst)
  sp+4:  a1 (fmt)
  sp+8:  a2 ("arg1")
  sp+12: a3 ("arg2")
  sp+16: s0 (旧值)
  sp+20: ra
  sp+24: va_list 变量 (1 slot)
  sp+28: a2 spill ← va_list 起点
  sp+32: a3 spill
  sp+36: arg3 ("arg3") ← 调用者栈参数
  sp+40: arg4 ("arg4")
  sp+44: arg5 ("arg5")

va_arg 遍历路径:
  sp+28 → "arg1"    ✓ (原 a2 寄存器)
  sp+32 → "arg2"    ✓ (原 a3 寄存器)
  sp+36 → "arg3"    ✓ (调用者栈)
  sp+40 → "arg4"    ✓
  sp+44 → "arg5"    ✓

 连续！无缝隙！
```

关键洞察：`a2`/`a3` 从底部的 register save 区（`sp[8..15]`）复制到帧顶的 spill 区（`sp[frame-8..frame-1]`），**跳过**了中间的 `s0`/`ra`/`slots`，使 `va_list` 能连续遍历。

---

## 返回值

| 类型 | 寄存器 |
|------|--------|
| 32 位整数/指针 | `a0` |
| 64 位 (`long long`) | `a0` (低 32 位), `a1` (高 32 位) |
| 小结构体 (≤ 4B) | `a0` |
| 小结构体 (5-8B) | `a0` (低), `a1` (高) |
| 大结构体 (> 8B) | 隐藏指针参数（额外的第 0 个参数） |

---

## 函数示例

### 叶子函数（无嵌套调用，不保存 ra）

```asm
square:
    mulu a0, a0, a0     ; a0 = x * x
    jalr zero, ra, 0    ; 直接返回
```

### 简单函数（有局部变量，无变参）

```asm
print:                 ; void print(char *str)
    addi sp, sp, -8
    sw   sp, s0, 0
    sw   sp, ra, 4
    addi s0, sp, 0     ; s0 = sp

_L1:
    mv   a1, a0        ; a1 = p = str
    addi a0, a0, 1     ; str++
    lbu  a1, a1, 0     ; a1 = *p（char 是 unsigned，用 lbu 零扩展）
    beq  a1, zero, @_L3
    addi a2, zero, -0x0C00 ; uart_dev DATA（0xFFFF_F400，从 r0 负偏移）
    sb   a2, a1, 0         ; *uart1_data = a1
    jal  zero, zero, @_L1

_L3:
    lw   ra, sp, 4
    lw   s0, sp, 0
    addi sp, sp, 8
    jalr zero, ra, 0
```

### 变参函数

```asm
__sprintf:             ; void __sprintf(char *dst, char *fmt, ...)
    addi sp, sp, -36
    sw   sp, a0, 0     ; sp[0]  = a0 (dst)
    sw   sp, a1, 4     ; sp[4]  = a1 (fmt)
    sw   sp, a2, 8     ; sp[8]  = a2 (arg1)
    sw   sp, a3, 12    ; sp[12] = a3 (arg2)
    sw   sp, s0, 16    ; sp[16] = s0
    sw   sp, ra, 20    ; sp[20] = ra
    addi s0, sp, 16    ; s0 = sp + 16

    lw   t0, sp, 8     ; a2 spill: t0 = MEM[sp+8]
    sw   sp, t0, 28    ; MEM[sp+28] = a2 (spill 副本)
    lw   t0, sp, 12    ; a3 spill: t0 = MEM[sp+12]
    sw   sp, t0, 32    ; MEM[sp+32] = a3 (spill 副本)

    addi a2, sp, 28    ; va_list = sp + 28
    sw   sp, a2, -4    ; MEM[sp-4] = va_list (存到局部变量)

    ; 函数体 ...

    ; 返回
    lw   ra, sp, 20
    lw   s0, sp, 16
    addi sp, sp, 36
    jalr zero, ra, 0
```

### 带栈参数的调用者

```asm
main:
    addi sp, sp, -8
    sw   sp, s0, 0
    sw   sp, ra, 4
    addi s0, sp, 0

    subi sp, sp, 12      ; 分配 12B 放溢出的 3 个参数

    ; arg5 at sp+8:
    lui  t0, .Lstring.9
    addi t0, t0, .Lstring.9
    sw   sp, t0, 8

    ; arg4 at sp+4:
    lui  t0, .Lstring.8
    addi t0, t0, .Lstring.8
    sw   sp, t0, 4

    ; arg3 at sp+0:
    lui  t0, .Lstring.7
    addi t0, t0, .Lstring.7
    sw   sp, t0, 0

    ; a0-a3:
    lui  a3, .Lstring.6  ; arg2
    addi a3, a3, .Lstring.6
    lui  a2, .Lstring.5  ; arg1
    addi a2, a2, .Lstring.5
    lui  a1, .Lstring.4  ; format
    addi a1, a1, .Lstring.4
    li   a0, 0x2000      ; dst buffer

    jal  ra, zero, @__sprintf

    subi sp, sp, -12     ; 释放参数区
    ...
```

---

## 快速参考

### 指令格式

```
lw   rd, rs1, imm16     ; load word
sw   rs1, rs2, imm16    ; store word
lbu  rd, rs1, imm16     ; load byte（零扩展）
lb   rd, rs1, imm16     ; load byte（符号扩展）
lhu  rd, rs1, imm16     ; load half（零扩展）
lh   rd, rs1, imm16     ; load half（符号扩展）
sb   rs1, rs2, imm16    ; store byte
sh   rs1, rs2, imm16    ; store half
srai rd, rs1, imm16     ; arithmetic shift right（立即数）
sra  rd, rs1, rs2       ; arithmetic shift right（寄存器）
sextb rd, rs1           ; sign extend 8→32
sexth rd, rs1           ; sign extend 16→32
addi rd, rs1, imm12     ; add immediate
subi rd, rs1, imm12     ; sub immediate
jalr rd, rs1, imm12     ; jump-and-link register
```

### 帧布局速查

| 偏移 | 内容 | 说明 |
|------|------|------|
| `sp+0` | `a0` 副本 | 仅变参 (vsave=16) |
| `sp+4` | `a1` 副本 | 仅变参 |
| `sp+8` | `a2` 副本 | 仅变参 |
| `sp+12` | `a3` 副本 | 仅变参 |
| `sp+vsave` | `s0` (旧值) | vsave=0 或 16 |
| `sp+vsave+4` | `ra` | 返回地址 |
| `sp+vsave+8` | callee-saves / slots | |
| `sp+frame-8` | a2 spill | 仅变参 (从 sp+8 复制) |
| `sp+frame-4` | a3 spill | 仅变参 (从 sp+12 复制) |
| `sp+frame+0` | 调用者溢出参数 | 帧外 |

### 序言/尾声

```asm
; 非变参: s0 = sp
    addi sp, sp, -frame
    sw   sp, s0, 0
    sw   sp, ra, 4
    addi s0, sp, 0

; 变参: s0 = sp + 16
    addi sp, sp, -frame
    sw   sp, a0, 0
    sw   sp, a1, 4
    sw   sp, a2, 8
    sw   sp, a3, 12
    sw   sp, s0, 16
    sw   sp, ra, 20
    addi s0, sp, 16
    lw   t0, sp, 8
    sw   sp, t0, frame-8
    lw   t0, sp, 12
    sw   sp, t0, frame-4

; 尾声 (通用)
    lw   ra, sp, vsave+4
    lw   s0, sp, vsave
    addi sp, sp, frame
    jalr zero, ra, 0
```

---

**ABI 版本**: 1.1  
**生成工具**: QBE + cproc (MyRISC-32 后端)  
**最后更新**: 2026-05-28
