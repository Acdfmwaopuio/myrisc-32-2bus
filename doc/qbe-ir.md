# QBE 编译器后端与中间表示（IR）

## 1. QBE 概览

QBE（Quick Backend Engine）是一个**极小但可用的编译器后端**，由 Michael Forney 等人开发。它的核心设计哲学是：**用 ~3K 行 C 代码实现一个能凑合用的后端**——相比 LLVM 的百万行，QBE 追求的是"恰好够用"。

### 1.1 设计目标

- **小**：完整后端代码约 3000 行
- **快**：编译速度快，适合 JIT 或增量编译场景
- **可嵌入**：无外部依赖，纯 C99
- **实用**：支持 x86-64、ARM64、RISC-V 64

### 1.2 应用场景

- 小型自制编译器的后端（如 [cproc](https://github.com/michaelforney/cproc)）
- 教育用途：演示 SSA 优化管线
- 嵌入式脚本语言的 JIT
- 需要快速生成"还能用的"代码的场景

---

## 2. QBE 的体系架构

### 2.1 总体流程

```
┌─────────┐     ┌──────────┐     ┌──────────┐     ┌────────┐
│ C 源码   │ ──→ │ 前端      │ ──→ │ QBE IL   │ ──→ │ 汇编   │
│          │     │ (cproc等) │     │ (文本IR) │     │ (.s)   │
└─────────┘     └──────────┘     └──────────┘     └────────┘
                                       │
                                       ↓
                                 ┌─────────────┐
                                 │ QBE 内部管线  │
                                 │ (SSA优化+后端)│
                                 └─────────────┘
```

QBE 接收**文本形式的中间语言**（IL）作为输入，输出 GAS 风格的汇编代码。

### 2.2 内部优化管线

```
输入 IL 文本
    ↓ parse.c — 解析文本 IR，构建内部数据结构
    ↓ fold.c — 常量传播 + 死代码消除（DCE）
    ↓ abi1  — 按 ABI 拆分聚合类型参数/返回值
    ↓ simpl — 控制流简化（合并空块、消除不可达块）
    ↓ fillpreds — 计算前驱表
    ↓ filluse — 计算 nuse（每个临时变量的引用计数）
    ↓ load.c — load 转发优化
    ↓ ssa.c — mem2reg + phi 填充（形成 Conventional SSA）
    ↓ T.isel — 指令选择（后端相关）
    ↓ fillrpo — 逆后序排列
    ↓ filllive — 活跃变量分析
    ↓ fillloop — 循环深度
    ↓ fillcost — 寄存器压力评分
    ↓ spill — 溢出决策
    ↓ rega — 寄存器分配
    ↓ T.emit — 汇编输出
```

**关键设计**：`filluse` 计算 nuse 在大多数优化之前完成。优化 pass 以 nuse 作为"是否还有人用这个值"的判断依据——这也正是 volatile load 问题的根源。

### 2.3 支持的架构

| 目标 | 目录 | 寄存器 |
|------|------|--------|
| amd64_sysv | amd64/ | 16 个通用寄存器 |
| amd64_apple | amd64/ | 同上，ABI 不同 |
| arm64 | arm64/ | 31 个通用寄存器 |
| rv64 | rv64/ | 32 个通用寄存器 |

所有架构共享相同的 SSA 优化管线（`fold.c`、`copy.c`、`load.c`、`ssa.c`、`spill.c`、`rega.c`），只有指令选择（`isel.c`）和汇编发射（`emit.c`）是后端特定的。

---

## 3. QBE 中间语言（IL）

### 3.1 文本格式概览

QBE IL 是一种**类 RISC 的线性三地址码**，以文本形式呈现。一个典型的函数：

```
export
function w $add(w %.1, w %.2) {
@start
    %.3 =w add %.1, %.2
    ret %.3
}
```

### 3.2 核心数据结构

#### Ref（引用）

```c
struct Ref {
    uint type:3;   // 引用类型
    uint val:29;   // 索引/立即数
};
```

| 类型 | 含义 | 例子 |
|------|------|------|
| `RTmp` | 临时变量（SSA 寄存器） | `%.1` |
| `RCon` | 常量池索引 | `42` |
| `RInt` | 类型索引 | `:int` |
| `RSlot` | 栈槽（alloc 分配） | （内部使用） |
| `RCall` | 调用槽 | （内部使用） |
| `RMem` | 内存操作数 | （内部使用） |

特殊 Ref：
- `R` — 空引用（`{RTmp, 0}`）
- `UNDEF` — 未初始化数据（`{RCon, 0}`）
- `CON_Z` — 常量 0（`{RCon, 1}`）

#### Ins（指令）

```c
struct Ins {
    uint op:30;     // 操作码
    uint cls:2;     // 类型类：Kw, Kl, Ks, Kd
    Ref to;         // 目标
    Ref arg[2];     // 两个操作数
};
```

每条指令最多两个源操作数和一个目标。

#### Blk（基本块）

```c
struct Blk {
    Phi *phi;           // phi 指令链表
    Ins *ins;           // 普通指令数组
    uint nins;          // 指令数量
    struct { short type; Ref arg; } jmp;  // 终结指令
    Blk *s1, *s2;       // 后继块
    Blk *link;          // 块链表
    uint id;            // 块 ID
    Blk **pred;         // 前驱表
    uint npred;         // 前驱数量
    // ...（优化用的临时字段）
};
```

#### Fn（函数）

```c
struct Fn {
    Blk *start;       // 入口块
    Tmp *tmp;         // 临时变量表
    Con *con;         // 常量池
    int ntmp, ncon;   // 数量
    uint nblk;        // 块数
    Blk **rpo;        // 逆后序排列
};
```

#### Con（常量）

```c
struct Con {
    enum { CUndef, CBits, CAddr } type;
    Sym sym;          // 符号（全局地址用）
    union { int64_t i; double d; float s; } bits;
    char flt;         // 浮点标记
};
```

#### Tmp（临时变量）

```c
struct Tmp {
    char name[NString];  // 调试名
    Ins *def;            // 定义指令
    Use *use;            // 使用表
    uint ndef, nuse;     // 定义/使用次数
    short cls;           // 类型类
    // ...（注册分配相关字段）
};
```

---

### 3.3 类型系统

QBE 只有 4 种标量类型，外加子字类型：

| 类 | 名称 | 大小 | 用途 |
|----|------|------|------|
| `w` | Word | 32 位 | 整数（int32 及以下） |
| `l` | Long | 64 位 | 整数/指针（int64） |
| `s` | Single | 32 位 | 单精度浮点 |
| `d` | Double | 64 位 | 双精度浮点 |

子字类型用于 load/store：

| 子字类型 | 含义 |
|----------|------|
| `sb` | 有符号字节 (~w) |
| `ub` | 无符号字节 (~w) |
| `sh` | 有符号半字 (~w) |
| `uh` | 无符号半字 (~w) |
| `sw` | 有符号字 (~l) |
| `uw` | 无符号字 (~l) |

类型后缀写在赋值目标之后：

```
%.1 =w add %.2, %.3     # 32 位加法
%.2 =l add %.3, %.4     # 64 位加法
```

---

### 3.4 指令集

QBE 指令约 50 条，分类如下（详见 `ops.h`）：

#### 算术与逻辑

| 指令 | 功能 |
|------|------|
| `add/sub` | 加减 |
| `neg` | 取反 |
| `div/rem/udiv/urem` | 除法/取模 |
| `mul` | 乘法 |
| `and/or/xor` | 位运算 |
| `sar/shr/shl` | 移位 |

#### 比较指令

| 指令 | 含义 |
|------|------|
| `ceqw/cnew` | 等于/不等于（32位） |
| `csltw/csgtw/...` | 有符号比较（32位） |
| `cultw/cugtw/...` | 无符号比较（32位） |
| `ceql/cnel/...` | 64 位比较 |
| `ceqs/cnes/...` | 单精度浮点比较 |
| `ceqd/cned/...` | 双精度浮点比较 |

#### 访存指令

| 指令 | 功能 |
|------|------|
| `load{sb,ub,sh,uh,sw,uw}` | 带符号扩展/零扩展的加载 |
| `load` | 完整宽度的加载 |
| `store{b,h,w,l,s,d}` | 不同宽度的存储 |

#### 类型转换

| 指令 | 功能 |
|------|------|
| `ext{sb,ub,sh,uh,sw,uw}` | 整数符号/零扩展 |
| `exts` | 单精度→双精度 |
| `truncd` | 双精度→单精度 |
| `stosi/stoui/dtosi/dtoui` | 浮点→整数 |
| `swtof/uwtof/sltof/ultof` | 整数→浮点 |
| `cast` | 位模式重解释 |

#### 栈分配

| 指令 | 功能 |
|------|------|
| `alloc4` | 分配 4 字节栈空间 |
| `alloc8` | 分配 8 字节 |
| `alloc16` | 分配 16 字节 |

#### 控制流

| 类型 | 功能 |
|------|------|
| `jmp @blk` | 无条件跳转 |
| `jnz %cond, @then, @else` | 条件跳转 |
| `ret %val` / `ret` | 返回 |
| `hlt` | 终止（异常） |

#### 特殊指令

| 指令 | 功能 |
|------|------|
| `copy` | 寄存器间拷贝 |
| `phi` | φ 函数（SSA 汇合） |
| `call` | 函数调用 |
| `barrier` | 内存屏障 |
| `par/arg` | 参数传递（内部） |
| `blit0/blit1` | 内存拷贝（内部） |
| `vaarg/vastart` | 可变参数函数支持 |

#### 比较条件的跳转

| 指令 | 含义 |
|------|------|
| `jfieq/jfine/jfisge/...` | 整数标志跳转 |
| `jffeq/jffge/jffgt/...` | 浮点标志跳转 |

### 3.5 数据段

QBE IL 还支持数据段定义，用于全局变量和常量：

```
data $mmio = { align 8 { l 4096, } }
data $msg = { b "hello", b 0 }
data $arr = { w 1, w 2, w 3 }
```

---

## 4. IL 语法完整示例

### 完整的函数

```
# 这是 QBE IL 注释
export
function w $factorial(w %.1) {
@start
    %.2 =w copy %.1
    %.3 =w copy 1
    jnz %.1, @loop, @end
@loop
    %.4 =w mul %.3, %.2
    %.5 =w sub %.2, 1
    %.3 =w copy %.4
    %.2 =w copy %.5
    jnz %.5, @loop, @end
@end
    ret %.3
}
```

### 带 phi 的 SSA 形式

```
export
function w $factorial_ssa(w %.1) {
@start
    jnz %.1, @loop, @end
@loop
    %.2 =w phi @start %.1, @loop %.3
    %.4 =w phi @start 1, @loop %.5
    %.3 =w sub %.2, 1
    %.5 =w mul %.4, %.2
    jnz %.3, @loop, @end
@end
    %.6 =w phi @start 1, @loop %.5
    ret %.6
}
```

---

## 5. QBE 的内存模型

### 5.1 临时变量（SSA 寄存器）

- 前缀 `%` + 数字，如 `%.1`、`%.2`
- 在函数范围内唯一编号
- 每个变量只能定义一次（LLVM 风格 SSA）或可重复定义（QBE 接受非 SSA 输入）
- 通过 `alloc` 分配的栈变量会被 mem2reg 提升为临时变量

### 5.2 标签

- 前缀 `@`，如 `@start`、`@body`
- 标识基本块

### 5.3 全局符号

- 前缀 `$`，如 `$mmio`、`$printf`
- 对应链接器符号

### 5.4 常量

- 直接写数值：`42`、`-1`
- 浮点用 `s_3.14`、`d_2.718` 语法

### 5.5 内存地址计算

QBE 使用一种称为 `Mem` 的结构表示地址：

```c
struct Addr {
    enum { MVar, MCon, MAll } type;
    Ref base;     // 基址寄存器
    Ref index;    // 索引寄存器
    int scale;    // 比例（1/2/4/8）
    int offset;   // 偏移
};
```

在 IL 中，内存地址由前端构造成 `loadw $arr` 或 `loadw %.1` 的形式；复杂的寻址模式在指令选择阶段由后端处理。

---

## 6. QBE 的设计特点与局限性

### 6.1 独特设计

**允许非 SSA 输入**：这是 QBE 和 LLVM 最重要的区别。前端可以直接写：

```
@loop
    %x =w add %x, 1     # 重新赋值，非法 SSA 但 QBE 接受
```

QBE 内部通过 `mem.c` + `ssa.c` 将非 SSA 形式转换为 Conventional SSA，这个过程类似于 LLVM 的 `mem2reg`。

**nuse 驱动优化**：`filluse` 在优化之前计算 nuse，多数 pass 依赖 nuse 做决策。这带来了一个隐患：如果一个值的 nuse 被前面的 pass 减少了，后续 pass 会误判为死代码——volatile 问题正是因此产生。

**轻量类型系统**：只有 4 种标量类型 + 子字类型，没有向量类型、没有结构体、没有指针类型（指针视为 `l`）。

### 6.2 局限性

- **无优化级别选择**：QBE 总是运行全部 pass
- **无向量化**：不支持 SIMD
- **无内联**：无跨过程优化
- **单线程**：不支持多线程编译
- **调试信息有限**：支持 `dbgloc` 但非常基础
- **无 LTO**：无非此即彼的链接时优化
- **无异常处理**：不支持 C++ 式的异常传播

### 6.3 以 3K 行实现"值得用"的后端

QBE 的独到之处在于：用极少的代码量实现了大多数日常 C 代码能正常编译。它不试图在所有场景下生成最优代码，而是在"够用"和"简单"之间找到了一个平衡点。

以下是一些关键数字：
- 完整后端：约 3000 行 C
- IR 定义 + 解析：约 1500 行
- 优化 pass：约 1500 行
- 每个架构后端：约 500-800 行

对比 LLVM 的数万行 pass、数百万行总代码，QBE 展示了"麻雀虽小五脏俱全"的设计哲学。

---

## 7. 参考资料

- [QBE 官网](https://c9x.me/compile/)
- [QBE 源码](https://git.sr.ht/~mcf/qbe)
- [cproc — QBE 前端的 C 编译器](https://github.com/michaelforney/cproc)
- [QBE SSA 详解](./qbe-ssa.md) — 同仓库中关于 SSA 的专门文档
