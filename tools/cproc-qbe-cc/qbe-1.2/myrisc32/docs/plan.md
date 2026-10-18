# QBE 后端适配计划：MyRISC-32

> 目标：为 QBE 实现 `t myrisc32` 后端，输出汇编文本，对接已有的原生汇编器 `myrisc32-none-abi-as`，通过 iverilog 仿真验证。

---

## 1. 架构总览

QBE 后端 = 每个目标 4 个源文件，注册到 `main.c` + `Makefile`：

```
myrisc32/
├── all.h          # 寄存器枚举、操作数属性、函数声明
├── targ.c         # Target 定义（寄存器集合、ABI/ISEL/emit hook）
├── abi.c          # ABI lowering（参数传递、prolog/epilog、vararg）
├── isel.c         # 指令选择（QBE IR → MyRISC-32 指令）
├── emit.c         # 汇编指令发射（指令模板、栈帧管理）
├── docs/
│   └── plan.md    # ← 本文档
└── tools →        # symlink: -> ../../../myrisc-32/tools/
```

参考：`rv64/` 是最近的参照来源，在它基础上精简（去掉浮点、TLS、ELF）。

**接口样式（`-t myrisc32`）**：

```
$ qbe -t myrisc32 -o foo.s foo.ssa
$ myrisc32-none-abi-as -i foo.s -o foo.hex -f hex
$ make cputb   # iverilog 仿真
```

---

## 2. 寄存器布局

### 物理寄存器（16 × 32-bit）

与汇编器 `abi_regs.h` 保持一致。

| 编号 | ABI 名 | QBE 枚举 | 分类 | 说明 |
|------|--------|----------|------|------|
| r0 | zero | ZR | 预留 | 恒 0（硬件写忽略） |
| r1 | ra | RA | 全局 | 返回地址 |
| r2 | sp | SP | 全局 | 栈指针 |
| r3 | gp | GP | 全局 | 全局指针（暂未用，可作为临时借用） |
| r4 | a0 | A0 | 调用者保存 | 参数/返回值 1 |
| r5 | a1 | A1 | 调用者保存 | 参数/返回值 2 |
| r6 | a2 | A2 | 调用者保存 | 参数 3 |
| r7 | a3 | A3 | 调用者保存 | 参数 4 |
| r8 | t0 | T0 | 调用者保存 | 临时 |
| r9 | t1 | T1 | 调用者保存 | 临时 |
| r10 | t2 | T2 | 调用者保存 | 临时 |
| r11 | t3 | T3 | 调用者保存 | 临时 |
| r12 | s0 | S0 | 被调用者保存 | 帧指针 (FP) |
| r13 | s1 | S1 | 被调用者保存 | 被保存 |
| r14 | s2 | S2 | 被调用者保存 | 被保存 |
| r15 | tp | S3 | 被调用者保存 | 线程指针（也可作临时借用） |

> 注意：ABI 使用 `tp=r15` 而非 `s3`，与汇编器完全一致。无浮点寄存器。

### 寄存器常量

```
GPR0   = A0           # 首个通用寄存器
NGPR   = 16           # 通用寄存器总数
NGPS   = 8            # 调用者保存参数寄存器数 (A0..T3)
NCLR   = 4            # 被调用者保存数 (S0..S3)
RSAVE  = {A0,..,T3}   # 8 个调用者保存
RCLOB  = {S0,..,S3}   # 4 个被调用者保存
RGLOB  = ZR|RA|SP|GP  # 全局存活（不含 FP=S0，QBE 内部管理）
```

---

## 3. ABI (abi.c)

### 调用约定

与 TCC 后端 `myrisc32-gen.c` 一致：

**参数传递**：
- 前 4 个参数依次放入 `a0..a3`（r4..r7）
- 超出部分压栈（右→左顺序，4 字节对齐，即 32-bit 每个参数 4 字节）
- 无浮点参数，无 struct 拆解。复杂 struct 用指针传递

**返回值**：
- 单 `w` 值 → `a0`（r4）
- 双 `w` 值（struct ≤ 8 字节）→ `a0, a1`（r4, r5）
- struct > 8 字节 → 调用者分配内存，指针传参

**被调用者保存**：
- `s0..s3`（r12..r15）由 callee 保存恢复
- `ra`（r1）由 callee 保存
- `sp`（r2）和 `s0`（r12, 作 FP）由 QBE 栈帧管理

### Vararg 处理（用户自定义）

⚠️ **用户修改**：可变参数函数遵循 **all-stack ABI**，不是标准寄存器+栈混合。

- 检测 `FUNC_ELLIPSIS` → 所有 `nb_args` 个参数**全部压栈**（reg_params=0）
- 调用方：一次性分配所有参数空间，逐个 `sw`，调用后恢复 sp
- 被调用方（va_start）：首变参地址 = `s0 + num_named_params * 4`
- TCC 实现参考（`gfunc_call` 和 `gen_va_start`）：

```c
// 调用方 (variadic):
addi sp, sp, -total       // 分配空间
sw reg, sp, i*4            // 逐个压栈
// ...call...
addi sp, sp, total         // 恢复

// 被调用方 va_start:
// push(s0 + num_named * 4) 作为 char* 地址 -> ap
```

### 栈帧布局

```
        高地址
+=================+
| 调用者栈帧       |
+-----------------+
| 保存的 ra(r1)   |
| 保存的 fp(s0)   |
+-----------------+ ← fp (s0)
| spill slots      |
|   (QBE 管理)     |
+-----------------+
| locals           |
+-----------------+
| callee-save regs |
+-----------------+
| 变参保存区       |  (仅 vararg 函数)
+=================+ ← sp (向下增长)
        低地址
```

---

## 4. 从 TCC 后端继承的关键经验

### 4.1 指令编码函数（可直接复用）

TCC 的 4 个编码函数已验证，位域与 `instruct_def.h` 完全一致：

```c
// I-type: opcode[7:0] | rd[11:8] | rs1[15:12] | simm16[31:16]
EI(opcode, rd, rs1, imm16);

// R-type: opcode[7:0] | rd[11:8] | rs1[15:12] | rs2[19:16]
ER(opcode, rd, rs1, rs2);

// SW-type: opcode[7:0] | imm_h[11:8] | rs1[15:12] | rs2[19:16] | imm_l[31:20]
ES(opcode, rs1, rs2, imm16);   // imm = {imm_h, imm_l}

// LUI: opcode[7:0] | rd[11:8] | uimm20[31:12]
EL(rd, uimm20);
```

### 4.2 立即数范围

- I-type `simm` = 16 位有符号 `[-32768, 32767]`，`addi rd, rs1, simm`
- 常数加载最优路径：
  - `[-32768, 32767]` → 单条 `addi rd, r0, imm16`
  - 超出 16 位 → `lui rd, hi20` + `addi rd, rd, lo16`

⚠️ **需要注意**：TCC 的 LUI+ADDI 拆法在有符号 `lo` 上有潜在 bug。当 `lo >= 0x800`（bit 11 为 1）时，ADDI 做符号扩展到负数，结果比预期少 `0x1000`。QBE 应正确处理——实际公式应为 `lui rd, ((fc + 0x800) >> 12) & 0xFFFFF` + `addi rd, rd, (int16_t)(fc & 0xFFF)` 如果 fc 高位不足（fc >> 12 本身< 0x80000）则 LUI 不需要 +1。

对于汇编器输出，直接发射 `li rd, fc` 伪指令（如果汇编器支持）最干净。

### 4.3 NOP 编码 = 0x00000001（⚠️ 重要经验）

```c
EI(OPCODE_ADDI, 0, 0, 0);   // addi r0, r0, 0 → 0x00000001
```

不能用 `0x00000000`——opcode 0 的微码会卡死在 `req_done`。

### 4.4 `shri` 编码方式

逻辑右移用 `shl`/`shli` + **bit 21 方向位**来实现：

```c
// R-type shr:  shli rd, rs1, rs2 的 shl 编码 + 0x00200000
o(OPCODE_SHL | (rd << 8) | (rs1 << 12) | (rs2 << 16) | 0x00200000);

// I-type shri:  shli rd, rs1, imm 的 shli 编码 + 0x00200000
o(OPCODE_SHLI | (rd << 8) | (rs1 << 12) | (shift_cnt << 16) | 0x00200000);
```

### 4.5 SW-type 分支编码

```
// beq/bneq/bgt/blt/bge/ble rs1, rs2, offset
// offset = {imm[15:12], imm[11:0]} → 编码：immlow[11:0]在高12bits，immhi[3:0]在rd字段
ES(opcode, rs1, rs2, offset);
```

注意 `offset` 是**字节偏移**（不是指令条数偏移），addr 相减即得。

### 4.6 JAL 偏移

`offset = target_addr - insn_addr`（从指令地址算，不是 PC+4）。一条指令跳过需 offset=8（两条 4 字节指令）。

### 4.7 函数调用模板

```c
// 直接调用（已知函数名）：JAL ra, r0, @func
jal ra, @func_name

// 间接调用（寄存器）：JALR ra, rs1, 0
jalr ra, rs1, 0
```

TCC 在生成 `jal` 时用了符号重定位来实现链接时符号解析。QBE 走汇编器路线，只需输出 `jal ra, @func_name`，重定位由汇编器处理。

### 4.8 寄存器映射 v2

⚠️ **用户修改**：与早期 TCC 实现不同，当前寄存器映射为：

```
zero=r0, ra=r1, sp=r2, gp=r3
a0=r4, a1=r5, a2=r6, a3=r7
t0=r8, t1=r9, t2=r10, t3=r11
s0=r12, s1=r13, s2=r14, tp=r15
```

注意：**没有 `s3` 别名**，`r15` 叫 `tp`。

### 4.9 字节加载行为

**2026-10 起有专门的符号加载指令**，不再需要在 ISEL/EMIT 里软件合成：

| 指令 | 语义 |
|---|---|
| `lbu rd, rs1, imm16` | 字节零扩展（原 `lb`，编码不变，改名） |
| `lb  rd, rs1, imm16` | 字节符号扩展（ALU `OP_SEXT8`） |
| `lhu rd, rs1, imm16` | 半字零扩展 |
| `lh  rd, rs1, imm16` | 半字符号扩展（ALU `OP_SEXT16`） |
| `sh  rs1, rs2, imm16` | 半字写 |
| `srai rd, rs1, imm16` | 算术右移（立即数，ALU `OP_SRA`） |
| `sra  rd, rs1, rs2` | 算术右移（寄存器移位量） |
| `sextb rd, rs1` / `sexth rd, rs1` | 8/16→32 符号扩展 |

后端 `emit.c` 的 `Oloadsb/Oloadub/Oloadsh/Oloaduh/Ostoreh/Osar/Oextsb/Oextsh`
都直接发对应指令。回归：`run_c_ops.sh`（25 项）。

---

## 5. 用户自定义的修改（与标准 TCC 不同）

| 项目 | TCC 原始 | 用户修改后 | QBE 后端需注意 |
|------|---------|-----------|--------------|
| **r15 别名** | `s3` | `tp` | 汇编器名用 `tp` 不是 `s3` |
| **Vararg ABI** | 参数寄存器 + 栈混合 | **All-stack**（全压栈） | abi.c `selvastart` 必须遵守 |
| **sb RAM bug** | 存在（req_byte_en 未用） | ✅ **已修复** | 没事了，sb 正常工作 |
| **NOP 编码** | `0x00000001` | `0x00000001` | 保持一致 |
| **伪指令支持** | 无 | `mv, li, ret, jr, call, push, pop, beqz, bnez` | QBE 输出原始指令（expand），可选择性使用伪指令简化输出 |
| **有符号乘/除** | 报错 | 报错 | 一致 |
| **算术右移** | 软件实现 ~10 条指令 | **报错**（用户明确不要） | isel 直接 err() |
| **LUI 立即数** | 20-bit | 20-bit | 与 TCC 一致 |

---

## 6. 指令选择 (isel.c)

### 6.1 报错项

| QBE Op | 原因 |
|--------|------|
| `Odiv` / `Orem` | 有符号除法/取余，MyRISC-32 硬件只支持无符号 |
| `Osar` | MyRISC-32 无算术右移指令，用户明确要求报错 |
| 浮点系列（`Oload Ks/Kd`, `Ostored`, `Oexts`, `Ocast Ks/Kd` 等） | 无 FPU |

### 6.2 立即数合法化 (`fixarg`)

参考 TCC 的 `load()` 函数：

```c
// 16-bit 范围内 → 单条 addi
if ((int16_t)fc == fc) {
    EI(OPCODE_ADDI, rr, 0, (int16_t)fc);
} else {
    // LUI + ADDI
    uint32_t hi = (uint32_t)fc >> 12;
    uint32_t lo = fc & 0xFFF;
    // 注意：当 lo >= 0x800 时需修正 hi（ADDI 符号扩展）
    if (lo >= 0x800) {
        hi = ((uint32_t)fc + 0x1000) >> 12;
        lo = (int16_t)(fc & 0xFFF);  // 符号扩展后的值
    }
    EL(rr, hi & 0xFFFFF);
    if (lo)
        EI(OPCODE_ADDI, rr, rr, (int16_t)(lo));
}
```

### 6.3 比较指令处理

| QBE 比较 | 策略 |
|----------|------|
| `Cieq` | `cmpu tmp, rs1, rs2` → `subi rd, tmp, -1` + 取反？→ 实际上：`cmpu rd, rs1, rs2` 后 `reqz` 模式 |
| `Cine` | 同上取反（`rnez`） |
| `Cisge/Cisgt/Cisle/Cislt` | `cmp` + 取反/交换判断是否需要 |
| `Ciuge/Ciugt/Ciule/Ciult` | `cmpu` + 同上 |
| `Ocsltl` (signed <) | `cmp rd, rs1, rs2` — `cmp` 做有符号比较，结果放 rd |
| `Ocultl` (unsigned <) | `cmpu rd, rs1, rs2` |

`cmp` 和 `cmpu` 的输出是布尔值（0/1），这正是 QBE 期望的。

### 6.4 跳转优化

QBE 默认生成 `cmp + jnz` 模式。可以合并为条件分支：

```
Oreqz(tmp) + Jjnz(tmp, @label) → beq rs, r0, @label
Ornez(tmp) + Jjnz(tmp, @label) → bneq rs, r0, @label
```

### 6.5 访存指令映射

| QBE Op | cls | MyRISC-32 | 备注 |
|--------|-----|-----------|------|
| `Oload` | Kw/Kl | `lw rd, rs1, 0(rs2)` | 字加载 |
| `Oloadsb` | — | `lb` + 软件符号扩展序列 | 见 4.9 |
| `Oloadub` | — | `lb rd, rs1, 0(rs2)` | 直接 lb，天然零扩展 |
| `Ostoreb` | Kw | `sb rs2, rs1, 0(rs2)` | 字节存（bug 已修复 ✅） |
| `Ostorew` | Kw | `sw rs2, rs1, 0(rs2)` | 字存 |
| `Ostorel` | Kl | `sw` | Kl 降级 32-bit |

---

## 7. 汇编发射 (emit.c)

### 7.1 指令映射表 (omap)

| QBE Op | cls | 汇编模板 | 备注 |
|--------|-----|---------|------|
| `Oadd` | w/l | `add %=, %0, %1` | R-type |
| `Osub` | w/l | `sub %=, %0, %1` | |
| `Oneg` | w/l | `sub %=, r0, %1` | 借 zero reg 做否定 |
| `Oudiv` | w/l | `divu %=, %0, %1` | |
| `Ourem` | w/l | `remu %=, %0, %1` | |
| `Omul` | w/l | `mulu %=, %0, %1` | |
| `Oand` | w/l | `and %=, %0, %1` | |
| `Oor` | w/l | `or %=, %0, %1` | |
| `Oxor` | w/l | `xor %=, %0, %1` | |
| `Oshr` | w/l | `shri %=, %0, %1` | 方向位编码 |
| `Oshl` | w/l | `shl %=, %0, %1` | |
| `Ocsltl` | w/l | `cmp %=, %0, %1` | 有符号 < |
| `Ocultl` | w/l | `cmpu %=, %0, %1` | 无符号 < |
| `Ostoreb` | Kw | `sb %0, %M1` | 字节存 |
| `Ostorew` | Kw | `sw %0, %M1` | 字存 |
| `Ostorel` | Kl | `sw %0, %M1` | Kl 降级 |
| `Oloadsb` | w/l | `lb %=, %M0` + 扩展 | 软件扩展 |
| `Oloadub` | w/l | `lb %=, %M0` | |
| `Oload` | Kw/Kl | `lw %=, %M0` | |
| `Ocopy` | w/l | `addi %=, %0, 0` | mv 伪指令 |
| `Oreqz` | w/l | `cmpu %=, %0, r0` → `subi %=, %=, 1` 需验证 | 生成布尔值 |
| `Ornez` | w/l | `cmpu %=, %0, r0` | |
| `Ocall` | — | `jal ra, @%0` 或 `jalr ra, %0, 0` | |
| `Osalloc` | Kl | `subi sp, sp, %0` | |
| `Oaddr` | Kl | `addi %=, fp, offset` | 栈上地址 |
| `Oblit0`/`Oblit1` | — | inline `lw`+`sw` 循环 | struct copy |
| `Onop` | — | `addi r0, r0, 0` | NOP 编码 `0x00000001` |
| `Obarrier` | — | （什么也不发射） | 内存屏障 |
| `Oextsb`/`Oextub` | w/l | `andi %=, %0, 0xFF` 等 | 截断到 8/16 位 |
| `Oextsw`/`Oextuw` | — | **NOP**（32-bit 目标无需 64-bit 扩展） | |
| `Ostosi`/`Ostoui` 等 | — | 报错 | 无 FP |

### 7.2 汇编输出格式

与 `myrisc32-none-abi-as` 兼容（参考 `test_demo.asm`）：

```
# QBE output for myrisc32

.text

function_name:
    addi sp, sp, -12
    sw s0, sp, 0
    sw ra, sp, 4
    addi s0, sp, 8
    ...
    lw ra, sp, 4
    lw s0, sp, 0
    addi sp, sp, 12
    jalr r0, ra, 0    // ret
```

语法规则：
- 指令格式：`<mnemonic> <dest>, <src1>, <src2/imm>` — 三操作数逗号分隔
- 寄存器：ABI 名（`sp, ra, a0..a3, t0..t3, s0..s3, zero`）
- 立即数：十进制或 `0x` 十六进制
- 标签行：`name:`（无缩进，指令用制表符缩进）
- 跳转标签：`@label_name`（`@` 前缀）
- 注释：`//`（QBE emit.c 调试注释用）
- `.text` 段标记：可选，汇编器接受

### 7.3 栈帧管理 (`emitfn`)

```
prolog:
    addi sp, sp, -frame_size
    sw s0, sp, 0         // 保存 FP
    sw ra, sp, 4         // 保存 RA
    addi s0, sp, 8       // FP = SP + 8

    // callee-save: s1, s2, s3 (if used)
    sw s1, sp, 8
    sw s2, sp, 12
    sw s3, sp, 16

    // 参数寄存器保存 a0..a3 (if needed)
    sw a0, sp, offset0
    sw a1, sp, offset1
    sw a2, sp, offset2
    sw a3, sp, offset3

epilog:
    // restore callee-save
    lw s1, sp, 8
    lw s2, sp, 12
    lw s3, sp, 16

    lw s0, sp, 0
    lw ra, sp, 4
    addi sp, sp, frame_size
    jalr r0, ra, 0       // ret（或 emit `ret` 伪指令）
```

---

## 8. 文件结构和构建集成

### 新增目录

```
myrisc32/
├── all.h
├── targ.c
├── abi.c
├── isel.c
├── emit.c
└── docs/
    └── plan.md
```

### symlink 到原生工具链

```
myrisc32/tools → ../../../myrisc-32/tools/
```

（已建立）这样 can 直接 `#include "tools/assembler/src/instruct_def.h"` 拿到权威 opcode 定义。

### Makefile 改动

```makefile
MYRISC32OBJ = myrisc32/targ.o myrisc32/abi.o myrisc32/isel.o myrisc32/emit.o
OBJ = $(COMMOBJ) $(AMD64OBJ) $(ARM64OBJ) $(RV64OBJ) $(MYRISC32OBJ)

$(MYRISC32OBJ): myrisc32/all.h

# config.h 新增 case
*myrisc32*|*myrisc*)
    echo "#define Deftgt T_myrisc32"
```

### main.c 改动

```c
extern Target T_myrisc32;

static Target *tlist[] = {
    &T_amd64_sysv, &T_amd64_apple,
    &T_arm64, &T_arm64_apple,
    &T_rv64,
    &T_myrisc32,
    0
};
```

---

## 9. 实施顺序（按依赖排列）

### Phase 1：骨架 + 自检通过

- [x] 创建 `myrisc32/` 目录
- [x] 创建 `all.h` — 寄存器枚举，取消浮点
- [x] 创建 `targ.c` — 注册 target，`emitfin` 空实现（无 ELF，只关文件）
- [x] 修 `Makefile` / `config.h` / `main.c`
- [x] `tools/` symlink
- [x] `make qbe` 通过，`qbe -t myrisc32 -t ?` 输出 `myrisc32`

### Phase 2：ABI lowering

- [x] `abi.c`：
  - `selpar` — 参数从 `a0..a3` 和栈加载，注册存储
  - `selcall` — 参数送入 `a0..a3` 或压栈（**vararg all-stack**）
  - `selret` — 返回值放 `a0`
  - `selvastart` / `selvaarg` — 可变参数 all-stack ABI
  - 去掉所有浮点和 struct 复杂处理

### Phase 3：指令选择

- [x] `isel.c`，参考 TCC 的 `gen_opil` + `load` 实现：
  - `fixarg` — 立即数 16 位范围内验证，超出拆 LUI+ADDI
  - `selcmp` — 映射到 `cmp`/`cmpu`，`reqz`/`rnez` 实现等于/不等
  - `seljmp` — 合并为条件分支
  - `sel` — 报错处理：`Odiv`/`Orem`/`Osar` + 所有浮点操作
  - `sel` — `Oloadsb` 特殊处理：`lb` + 软件符号扩展

### Phase 4：汇编发射

- [x] `emit.c`，参考 TCC 的编码函数 + `rv64/emit.c` 的结构：
  - `omap[]` 指令模板表（见 7.1）
  - `emitfn` — 栈帧 prolog/epilog
  - `loadcon` — 常数加载（16 位内 `addi`，超出 `lui+addi`，留意符号扩展）
  - `emitins` — 指令发射 dispatch
  - `fixmem` — 大偏移拆解（> 16 位 offset 用临时寄存器计算）
  - `emitfin` — 关闭文件（不是 ELF finisher）

### Phase 5：测试

- [x] 写最小 SSA 测试文件（纯算术、函数调用、分支）
- [x] QBE → asm → 汇编器 → hex → iverilog 仿真
- [x] 与 TCC 编译相同 C 程序的输出对照验证
- [x] 适配 QBE 现有 test suite 中与 MyRISC-32 兼容的部分

---

## 10. 已知限制 / TODO

| 项目 | 状态 | 备注 |
|------|------|------|
| 有符号除法 `Odiv`/`Orem` | ❌ 报错 | |
| 算术右移 `Osar` | ❌ 报错 | TCC 有软件实现但用户要求报错 |
| 浮点 `Ks/Kd` | ❌ 报错 | |
| `l` 64-bit 运算 | ⚡ 降级 32-bit | 所有 `Kl` 操作降级为 `Kw` |
| `Oload`/`Ostorel` | ⚡ 降级 `lw`/`sw` | 同上 |
| `Oextsw`/`Oextuw` | ⚡ NOP | 32-bit 目标无需 64-bit 扩展 |
| struct 参数 | ⚠️ 暂简化 | 全部拆为 int 指针传 |
| `blit0`/`blit1` | ⚠️ 暂未实现 | 需 inline `lw+sw` 循环 |
| 大偏移栈上访存 | ✅ 方案已定 | `addi` 临时寄存器 + `lw`/`sw` |
| sb byte-enable bug | ✅ 已修复 | 用户已修 RTL，不再影响 |
| LUI+ADDI 常数拆分 | ✅ 需小心 | 见 4.2，需要正确处理 lo >= 0x800 时的补偿 |

---

## 11. 参考资料

- [QBE IL 文档](../doc/il.txt)
- [QBE ABI 文档](../doc/abi.txt)
- [QBE RV64 文档](../doc/rv64.txt)
- [MyRISC-32 ISA 定义](../tools/assembler/src/instruct_def.h)
- [MyRISC-32 ABI 寄存器](../tools/assembler/src/abi_regs.h)
- [MyRISC-32 汇编器用法](../tools/assembler/test/README.md)
- [TCC 后端参考](../../../../myrisc-32/tools/tcc-src/README) — 已验证 ABI 和指令编码
- [TCC 后端源码](../../../tcc-mob/myrisc32-gen.c) — 1500+ 行的经验库
