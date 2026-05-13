# QBE MyRISC-32 后端移植指南

## 1. 概述

为 QBE 添加一个 MyRISC-32 后端，使其能将 IL 编译为 MyRISC-32 汇编代码（随后由 `myrisc32-none-abi-as` 汇编为 hex 格式）。

**当前工具链：**

```
C 源码 ─→ cproc ─→ QBE IL ─→ QBE (rv64) ─→ rv64.s
                                ↓
                      QBE (myrisc32) ─→ myr32.s
                                     ─→ myrisc32-as ─→ myr32.hex
```

MyRISC-32 对 QBE 后端移植有一些特殊之处：

- **32 位目标**：`w`（32-bit）与 `l`（64-bit）在 QBE 中本是两种宽度；在 32 位目标上 `l` 也是 32 位，映射到同一个寄存器组
- **无浮点**：无需 `s`（single）和 `d`（double）类型支持
- **自定义汇编器**：`myrisc32-none-abi-as`，与 GAS 语法不同
- **裸机（bare-metal）**：无操作系统，无 ELF，最终输出 Intel HEX 格式
- **MMIO**：通过 `barrier` 指令保证 volatile 语义

---

## 2. QBE 后端架构

### 2.1 六个必需文件

| 文件 | 功能 | 行数参考 (rv64) |
|------|------|----------------|
| `<arch>/all.h` | 寄存器枚举、类型定义、函数声明 | ~50 |
| `<arch>/targ.c` | Target 描述符（寄存器布局、ABI 回调） | ~55 |
| `<arch>/isel.c` | 指令选择：把 IL 指令映射为架构指令 | ~255 |
| `<arch>/emit.c` | 汇编发射：将指令打印为汇编文本 | ~570 |
| `<arch>/abi.c` | 函数调用 ABI（参数传递、返回值） | ~650 |
| `Makefile` 修改 + `main.c` 注册 + `ops.h` 扩展 | 集成 | 数行 |

总计约 1600 行（参考 rv64）。

### 2.2 流程

```
parse → fold → abi0 → abi1 → simpl → fillpreds → filluse → load/ssa
  → <arch>/isel.c → fillrpo → filllive → fillloop → fillcost → spill
  → rega → <arch>/emit.c → 汇编文件
```

后端只参与两个钩子：
- `.isel = myr32_isel` — 指令选择
- `.emitfn = myr32_emitfn` — 汇编发射

---

## 3. 分步实现

### 3.1 第一步：目录与 all.h

**位置：** `qbe-1.2/myr32/all.h`

```c
#include "../all.h"

enum Myr32Reg {
    /* caller-save */
    T0 = RXX + 1,           /* r13 */
    T1, T2,                 /* r14, r15 */
    A0, A1, A2, A3,        /* r5-r8 */

    /* callee-save */
    S0, S1, S2, S3,        /* r9-r12 */

    /* reserved */
    ZERO,                   /* r0 — 硬写 0 */
    RA,                     /* r1 — 返回地址 */
    SP,                     /* r2 — 栈指针 */
    GP, TP,                 /* r3, r4 — 裸机可能不用，但保留 */

    NGPR = TP - T0 + 1 + 1, /* 实际可用通用寄存器数 */
    NGPS = A3 - T0 + 1,    /* caller-save GP 数量 */
    NCLR = S3 - S0 + 1,    /* callee-save 数量 */
};

/* 因为 myrisc32 没有浮点 */
#define NFPR  0
#define NFPS  0

/* targ.c */
extern int myr32_rsave[];
extern int myr32_rclob[];
extern OpDesc myr32_op[];

/* abi.c */
bits myr32_retregs(Ref, int[2]);
bits myr32_argregs(Ref, int[2]);
void myr32_abi(Fn *);

/* isel.c */
void myr32_isel(Fn *);

/* emit.c */
void myr32_emitfn(Fn *, FILE *);
```

**关键点：**
- rv64 有 `FT0..FT11` 等浮点寄存器；MyRISC-32 全不要
- `NGPR` 和 `NFPR` 是 Target 描述符用到的
- `RXX` 是 QBE 内部 "不是寄存器" 的标记，从 RXX+1 开始定义寄存器

### 3.2 第二步：targ.c

**位置：** `qbe-1.2/myr32/targ.c`

```c
#include "all.h"

int myr32_rsave[] = {
    T0, T1, T2,
    A0, A1, A2, A3,
    -1
};
int myr32_rclob[] = {
    S0, S1, S2, S3,
    -1
};

#define RGLOB (BIT(RA) | BIT(SP))

static int
myr32_memargs(int op)
{
    (void)op;
    return 0;  /* MyRISC-32 不支持内存操作数 */
}

Target T_myr32 = {
    .name = "myr32",
    .gpr0 = T0,
    .ngpr = NGPR,
    .fpr0 = 0,
    .nfpr = 0,
    .rglob = RGLOB,
    .nrglob = 2,
    .rsave = myr32_rsave,
    .nrsave = {NGPS, 0},
    .retregs = myr32_retregs,
    .argregs = myr32_argregs,
    .memargs = myr32_memargs,
    .abi0 = elimsb,
    .abi1 = myr32_abi,
    .isel = myr32_isel,
    .emitfn = myr32_emitfn,
    .emitfin = myr32_emitfin,   /* 自定义 emit finisher */
    .asloc = ".L",
};
```

### 3.3 第三步：abi.c

ABI 的设计参考 `rv64/abi.c`，但改成 MyRISC-32 的调用约定：

- **参数传递**：前 4 个参数在 `a0, a1, a2, a3`（r5-r8），其余入栈
- **返回值**：`a0`（r5）
- **返回地址**：`ra`（r1），由 `jalr` 指令自动设置
- **栈布局**：

```
高地址
+============+
| 参数溢出区   |
+------------+
| 保存的 s0-s3 |
+------------+
| 局部变量槽    |
+------------+
| 保存的 ra    | ← fp (= sp 调整后)
+============+ ← sp（16 字节对齐）
低地址
```

ABI 函数需要做：

- `myr32_retregs()`：返回哪些寄存器包含返回值（通常是 `BIT(A0)`）
- `myr32_argregs()`：返回哪些寄存器包含参数（通常是 `BIT(A0) | BIT(A1) | BIT(A2) | BIT(A3)`）
- `myr32_abi()`：根据参数数量决定哪些放寄存器/栈上

### 3.4 第四步：isel.c（指令选择）

规模参考 `rv64/isel.c`（255 行）。主要工作：

#### 4a. 处理立即数

MyRISC-32 的 I-type 立即数是 16 位有符号。大于此范围的立即数需要拆成 `LUI + ADDI` 多步加载。

```c
static void
fixarg(Ref *r, int k, Ins *i, Fn *fn)
{
    /* 1. 常数 → 如果需要拆 LUI+ADDI */
    /* 2. 临时变量 → 如果类型转换需要 */
    /* 3. 栈槽 → 加载地址 */
}
```

#### 4b. 比较指令

QBE 的比较指令（`csltw`, `ceqw`, `cnew` 等）需要映射为 MyRISC-32 的 `cmp` 指令。

**方案：先在 `isel` 中生成 `sub` + `cmp` 组合，好用的方式后续优化。**

```c
/* csltw 映射 */
/* C 的 a < b */
/*   QBE: %r =w csltw %a, %b */
/*   MyR32: temp = SUB a, b ; r = CMP temp */
```

#### 4c. 跳转

`jnz` 映射为 `bneq`（或 `beq` + 有条件跳转的逆逻辑）。

#### 4d. `alloc4` / `alloc8` / `alloc16`

按 rv64 的方式处理：计算栈槽偏移，将 `alloc` 替换为 `Onop`。

#### 4e. 无浮点指令

如果遇到 `s`/`d` 类型的指令，直接 assert(0) 报错。

#### 4f. barrier

命令 `Obarrier` 在 isel 中映射为 `Onop`（即不产生任何代码），因为 MyRISC-32 没有硬件 barrier。volatile 的语义仅通过阻止 QBE 自身的优化来保证。

### 3.5 第五步：emit.c（汇编发射）

规模参考 `rv64/emit.c`（566 行）。核心是一个 `omap[]` 指令映射表：

```c
static struct {
    short op;
    short cls;
    char *asm;
} omap[] = {
    { Oadd,    Kw, "add %=, %0, %1" },
    { Osub,    Kw, "sub %=, %0, %1" },
    // ...更多指令
    { Oload,   Kw, "lw %=, %M0" },
    { Ostorew, Kw, "sw %0, %M1" },
    { Ostoreb, Kw, "sb %0, %M1" },
    { Oloadsb, Kw, "lb %=, %M0" },
    { Oloadub, Kw, "lbu %=, %M0" },
    { Ocall,   Kw, "jalr %0" },
    { Ocopy,   Kw, "mv %=, %0" },   /* 伪指令 → addi rd, rs, 0 */
    { NOp, 0, 0 }                    /* 结束标记 */
};
```

#### 5a. 6 个关键 emit 函数

| 函数 | 作用 |
|------|------|
| `slot()` | 计算栈槽偏移（fp 到变量的偏移） |
| `emitf()` | 格式化输出指令（处理 `%=`, `%0`, `%1`, `%M`, `%k` 等占位符） |
| `loadcon()` | 输出立即数加载（`li` 伪指令或 `LUI + ADDI`） |
| `fixmem()` | 处理内存地址超出范围的情况 |
| `emitins()` | 单条指令的任务分派 |
| `myr32_emitfn()` | 整个函数的 prologue/epilogue + 代码块输出 |

#### 5b. 寻址模式

MyRISC-32 的 `lw` 使用寄存器基址（无偏移量，或偏移在指令编码中？）。

从 MEMORY.md 看，MyRISC-32 的编码：
```
I-type: op[7:0] | rd[11:8] | rs1[15:12] | simm16[31:16]
SW-type: op[7:0] | imm_h[11:8] | rs1[15:12] | rs2[19:16] | imm_l[31:20]
```

`lw` 的编码使用 `I-type`，有 16 位 signed 偏移量（simm16）。
`sw` 的编码使用 `SW-type`，有 12 位（imm_h 4bit + imm_l 12bit）。

在 emit 中，`%M0` 需要输出类似 `rs(imm)` 的形式，汇编器处理。

#### 5c. 栈帧布局

```
高地址
+============+
| 参数溢出     | ← old_sp (传入前的 sp)
+------------+
| 保存的 s0-s3 | (若被使用)
+------------+
| 保存的 ra    |
| 保存的 fp    | ← fp
+------------+
| 局部变量槽    | (fn->slot * 4 字节)
+------------+
| 对齐填充     |
+============+ ← sp（4 字节对齐？）
低地址
```

#### 5d. 函数进出序列

Prologue（函数开头）：
```asm
sw ra, -4(sp)
sw fp, -8(sp)          # 保存旧 fp
addi fp, sp, -8       # 设置 fp = sp - 8
addi sp, sp, -frame   # 分配栈帧 (frame = 4*slot + 对齐)
# ... 如有 callee-save → 逐一 sw sX, offset(sp)
```

Epilogue（函数返回）：
```asm
# ... 如有 callee-save → 逐一 lw sX, offset(sp)
addi sp, fp, 8        # 恢复 sp
lw ra, 4(fp)          # 恢复 ra
lw fp, 0(fp)          # 恢复 fp
jalr zero, ra, 0      # ret，用 jalr r0, ra, 0
```

这里注意 MyRISC-32 的 ABI：`ra`（r1）保存返回地址，`jal` 指令自动写入 `ra`。

**注意：上述伪指令 `addi`、`sw` 等在汇编器中需要用真实指令名**

参考 MyRISC-32 指令集：
- `addi rd, rs, imm` → opcode 0x01
- `sw rs2, rs1(imm)` → 即 store word，opcode 0x41

汇编器支持 ABI 别名，所以可以写 `sw ra, -4(sp)` 这样的语句。

### 3.6 注册后端

#### Makefile 改动（`qbe-1.2/Makefile`）

```makefile
MYR32OBJ  = myr32/targ.o myr32/abi.o myr32/isel.o myr32/emit.o

$(MYR32OBJ): myr32/all.h

qbe: $(OBJ) $(MYR32OBJ)      # 链接时带上 myr32 目标文件

check-myr32: qbe
    TARGET=myr32 tools/test.sh all
```

#### main.c 改动

```c
/* 文件顶部 */
extern Target T_myr32;

/* target table */
Target *targets[] = {
    &T_amd64_sysv,
    &T_amd64_apple,
    &T_arm64,
    &T_arm64_apple,
    &T_rv64,
    &T_myr32,   /* 新增 */
    NULL
};
```

---

## 4. 32 位目标的特殊处理

### 4.1 w/l 同宽问题

QBE 的 `w` = 32-bit, `l` = 64-bit。MyRISC-32 是 32 位，没有 64 位操作。

**解决思路（二选一）：**

**方案 A：isel 中把 Kl 当作 Kw 处理（推荐）**

在 `isel.c` 的 `fixarg` 中，遇到 `k == Kl` 的指令都当作 `Kw` 处理。emit 时 Kl 也生成 32 位指令。

```c
/* isel.c */
/* 32-bit target: Kl = Kw */
if (k == Kl) k = Kw;
```

**方案 B：在 emit 中对 Kl 和 Kw 使用相同的 32 位指令**

在 `omap[]` 中为 Kl 和 Kw 条目都填入 32 位汇编模板。

### 4.2 alloc4/alloc8/alloc16 和指针

`alloc4` 等返回类型 `Kl`（long/pointer）。在 32 位目标上指针就是 32 位。

指针运算（地址加减）使用 `w` 类型指令即可。emit.c 中 Kl 的 load/store 生成 `lw`/`sw`（32 位），而非 rv64 的 `ld`/`sd`（64 位）。

### 4.3 无浮点

emit 的 omap[] 中完全不包含 `s`/`d` 类指令。isel 遇到浮点操作时直接 `assert(0)` 报错。

如果将来需要软浮点，可以在 isel 中插入对软浮点函数（如 `__addsf3`）的调用，但初期建议直接不支持。

### 4.4 ELF 发射器的替换

QBE 默认使用 `elf_emitfin()` 来补全 ELF 文件的 .note.GNU-stack 等 section。

对于 MyRISC-32 的裸机目标，输出的是纯汇编文本给自定义汇编器，`emitfin` 应该输出：

```c
void myr32_emitfin(FILE *f)
{
    /* 对于裸机目标，可能不需要 ELF 段头 */
    /* 如果汇编器需要，可以输出 .text 等指令 */
    fputs(".text\n", f);  /* 如果需要 */
}
```

**或者定义为 `null_emitfin`，什么也不做：**

```c
void myr32_emitfin(FILE *f)
{
    (void)f;
    /* 裸机输出：最终由汇编器决定二进制格式 */
}
```

---

## 5. 与 cproc 集成

cproc （`qbe.c`）需要在代码生成时为 MyRISC-32 输出正确的 QBE IL：

**需要关注的点：**

### 5.1 指针类型

cproc 目前将指针输出为 `l` 类型。对于 32 位目标，指针应该是 `w`：

```c
/* qbe.c 需要根据目标架构选择 qbetype */
static struct qbetype
qbetype(struct type *t)
{
    switch (t->kind) {
    case TYPEPOINTER:
        return (struct qbetype){
            .base = Kw,      /* 32-bit: 指针用 'w' */
            .load = Oload,
            .store = Ostorew,
        };
    // ...
    }
}
```

### 5.2 alloc 类型

`alloc4` 等返回 `l`（因为在 64 位上是 long），但 MyRISC-32 需要 `l` 也是 32 位。这在 isel 中统一处理。

---

## 6. 联合汇编器：最终产出 hex

目标：`cproc → QBE → myr32.s → myrisc32-none-abi-as → myr32.hex`

```
#!/bin/sh
out="${2:-a.hex}"

# 1. cproc 编译 C 到 QBE IL
# 2. QBE 编译 IL 到 MyRISC-32 汇编
# 3. myrisc32-as 汇编为 hex
cd path/to/myrisc32/tools/assembler
./myrisc32-none-abi-as \
    -i "$1"     \    # 输入 .s 文件
    -o "$out"   \    # 输出 hex
    -f hex           # hex 格式
```

### 汇编器注意事项

QBE emit 输出的汇编必须被 `myrisc32-none-abi-as` 理解。需要确认汇编器支持：

- [ ] `.text` / `.data` section 指令
- [ ] `.globl` 符号声明
- [ ] `.balign` / `.align` 对齐
- [ ] `label:` 标签语法
- [ ] `lw rd, rs(imm)` 寻址语法
- [ ] 伪指令：`li rd, imm`（load immediate）
- [ ] 伪指令：`mv rd, rs`（move）
- [ ] `la rd, symbol`（load address）
- [ ] `call symbol`（函数调用）
- [ ] `ret`（函数返回）
- [ ] 注释格式

可能需要添加汇编器对此类高级语法（伪指令、la、call）的支持。

---

## 7. 测试策略

### 7.1 单元级验证

QBE 自带的 `tools/test.sh` 可以指定目标运行所有测试：

```sh
make check     # 默认 amd64
TARGET=myr32 tools/test.sh all  # 用 myr32 后端运行
```

测试文件是 `.ssa`——纯 QBE IL，不经过 cproc。这是后端开发中最快的测试方式。

### 7.2 集成测试：C 到 hex

直接用 cproc 编译 C 代码，走 MyRISC-32 后端：

```sh
cproc-qbe test.c 2>/dev/null | \
    qbe -t myr32 -o test.s
myrisc32-none-abi-as -i test.s -o test.hex -f hex
```

### 7.3 仿真验证

用 iverilog + MyRISC-32 的 `cputb.v` 仿真验证 hex 文件：

```sh
# 将 test.hex 复制到 data/ram_init.hex
# 运行仿真
make cputb
gtkwave /tmp/cpu.vcd
```

### 7.4 MMIO 测试

利用 `riscv64-test/` 目录的测试用例，修改为 MyRISC-32 后端：

```
riscv64-test/test_mmio.c  →  cproc →  QBE myr32 →  myrisc32-as →  hex
riscv64-test/test_poll.c  →  cproc →  QBE myr32 →  myrisc32-as →  hex
```

---

## 8. 开发路线图（建议）

| 阶段 | 内容 | 行数 |
|------|------|------|
| **Phase 1** | 创建 `myr32/` 目录 + 空骨架（all.h, targ.c, abi.c, isel.c, emit.c） | ~100 |
| **Phase 2** | 实现 emit.c：整数运算、load/store、jump——使 `test.ssa` 能通过 | ~400 |
| **Phase 3** | 实现 isel.c：处理 move、常数、外部地址 | ~200 |
| **Phase 4** | 实现 abi.c：参数传递、返回值 | ~400 |
| **Phase 5** | 集成到 Makefile + main.c | ~10 |
| **Phase 6** | QBE test suite 全部通过 | 调试 |
| **Phase 7** | cproc 到 hex 全链路跑通 | 调试 |
| **Phase 8** | MMIO volatile 验证 | 调试 |
| **Phase 9** | 可选：添加汇编器伪指令支持（la, call, li） | ~100 |
| **Phase 10** | 可选：软浮点支持 | ~300 |

---

## 9. 参考资料

| 资源 | 说明 |
|------|------|
| `qbe-1.2/rv64/` | 最接近的参考（RISC 风格、无 flags 寄存器） |
| `qbe-1.2/arm64/` | 另一个 RISC 后端，也是较好的参考 |
| `qbe-1.2/doc/il.txt` | QBE IL 规范 |
| `qbe-1.2/ops.h` | 所有 IL 操作及其类型约束 |
| `qbe-1.2/all.h` | QBE 核心数据结构（Target, Fn, Ins, Blk 等） |
| `qbe-1.2/parse.c` | IL 解析器——可了解 IL 到内部 IR 的转换 |
| `~/myrisc-32/tools/assembler/` | MyRISC-32 汇编器源码 |
| `~/myrisc-32/tools/assembler/test/` | 汇编器测试用例（指令编码参考） |
| `~/myrisc-32/cpu_main.v` | CPU RTL（指令集参考） |
| `~/myrisc-32/tbs/cputb.v` | 仿真测试平台 |
