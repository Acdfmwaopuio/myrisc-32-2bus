# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `legacy/tests/test_bge_ble.asm`

### 原第 1–5 行

> MyRISC-32 bge/ble 测试程序
> 验证条件 1 (bge): >= 成立(分支) 和 >= 不成立(不分支)
> 验证条件 2 (ble): <= 成立(分支) 和 <= 不成立(不分支)
> 用标签引用的 16 位偏移来跳转
> 结果可见性：addi zero, aX, 0

## `legacy/tests/test_branch.asm`

### 原第 1–10 行

> 分支指令测试：bneq / bgt / blt
> 结果验证方式：每条分支后写寄存器，波形中可见执行路径
> 测试策略：
> 每条分支指令配置两个出口：
> 出口 A：紧跟在分支指令后（条件不满足时执行）
> 出口 B：分支目标（条件满足时跳转）
> 每个出口写不同的寄存器值，波形中可见走了哪条路

### 原第 20–24 行

> 1. bneq: t0 != t1 → 应跳转（1 ≠ 2）
> a0 = 出口见证值
> 正确时: a0 = 0x10（分支目标），不执行 0xFF

### 原第 31–34 行

> 2. bneq: t0 == t2 → 不跳转（1 = 1）
> 正确时: a1 = 0x21（紧接指令），不执行 0xFF

### 原第 40–43 行

> 3. bgt: t1 > t0 → 应跳转（2 > 1）
> 正确时: a1 = 0x30（分支目标）

### 原第 49–52 行

> 4. bgt: t0 > t1 → 不跳转（1 < 2）
> 正确时: a0 = 0x40（紧接指令）

### 原第 58–61 行

> 5. bgt: s0(-1) > t0(1) → 不跳转（有符号：-1 < 1）
> 正确时: a2 = 0x50（紧接指令）

### 原第 67–70 行

> 6. blt: t0 < t1 → 应跳转（1 < 2）
> 正确时: a0 = 0x60（分支目标）

### 原第 76–79 行

> 7. blt: t1 < t0 → 不跳转（2 > 1）
> 正确时: a1 = 0x70（紧接指令）

### 原第 85–88 行

> 8. blt: s0(-1) < t0(1) → 应跳转（有符号：-1 < 1）
> 正确时: a0 = 0x80（分支目标）

### 原第 94–97 行

> 9. blt: s0(-1) < s0(-1) → 不跳转（相等）
> 正确时: a1 = 0x90（紧接指令）

## `legacy/tests/test_jalr.asm`

### 原第 1–6 行

> JALR 测试 - 仅测试汇编编码
> jalr rd, rs1, imm16  → 编码: I-type {opcode, rd, rs1, imm}
> 伪指令:
> ret    = jalr r0, r1, 0
> jr rs  = jalr r0, rs, 0
> call @t = jalr r1, r0, @t

## `legacy/tests/test_rtype.asm`

### 原第 1–7 行

> 测试新增 R-type 微码
> and/or/xor/not: 仅测一次
> cmp (有符号): 全部比较条件
> cmpu(无符号): 全部比较条件
> 结果可见于寄存器 a0，波形中查看

### 原第 35–38 行

> cmp (有符号比较)
> Verilog: $signed(p1) < $signed(p2) → result = -1
> $signed(p1) > $signed(p2) → result =  1
> $signed(p1)==$signed(p2) → result =  0

### 原第 76–79 行

> cmpu (无符号比较)
> Verilog: p1 < p2 (unsigned) → result = -1
> p1 > p2 (unsigned) → result =  1
> p1 == p2 (unsigned) → result =  0

## `legacy/tests/str_utils_3.c`

### 原第 21–34 行

> void __sprintf(char* buf, char* fmt, uint32_t* args)
> {
>     char *p = buf, t;
>     int *ap = (int*)args;
>
>     while(1)
>     {
> 	 t = *fmt;
> 	 if(!t)break;
> 	 fmt++;
> 	 *p = t;
> 	 p++;
>     }
> }

