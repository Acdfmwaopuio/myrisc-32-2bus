# QBE SSA 详解

## 1. 概述

QBE（Quick Backend Engine）是一个轻量级编译器后端，接收一种类 RISC 的中间语言（IL，Intermediate Language）作为输入，生成多种架构的汇编代码。QBE 在内部使用**静态单赋值形式（SSA，Static Single Assignment）**来分析和优化程序。

但和其他编译器（如 LLVM）不同，**QBE 的 IL 输入不要求 SSA 形式**——这是它设计上最大的特点之一。

---

## 2. 什么是 SSA？

SSA 是编译器中间表示的一种属性，核心约束是：

> 每个变量只能被赋值一次（define once）。

```c
// C 代码
x = 1;
x = x + 1;    // x 被赋值两次
return x;
```

在 SSA 形式中，同一个源程序变量会被拆成多个版本：

```llvm
x1 = 1;
x2 = x1 + 1;
return x2;
```

### SSA 的好处

- **Def-Use 链简洁**：每个 use 唯一对应一个 def，无需数据流分析即可找到定义
- **优化方便**：常量传播、死代码消除、拷贝传播等优化在 SSA 下天然简单
- **简化依赖分析**：无需维护 def-use 链的增量更新

### 难题：控制流汇合

当同一个变量在两个不同分支中被赋值，然后汇合使用时，SSA 就遇到了问题：

```c
int f(int x) {
    int y;
    if (x)
        y = 1;
    else
        y = 2;
    return y;
}
```

`y` 在两个分支中被赋值，汇合点 `return y` 应该用哪个版本？

解决方法是引入 **φ 函数（Phi instruction）**：

```llvm
@if
    jnz %x, @then, @else
@then
    jmp @join
@else
    jmp @join
@join
    %y =w phi @then 1, @else 2
    ret %y
```

`phi` 指令根据控制流来自哪个前驱块，从参数列表中选择对应的值。

---

## 3. QBE 对 SSA 的独特处理

### 3.1 IL 输入不要求 SSA

LLVM 强制要求输入 IR 必须是 SSA 形式（phi 不可缺）。但 QBE 的 IL **允许非 SSA 代码**：

```
# 这在 QBE 中完全合法
@start
    %x =w copy 100
@loop
    %x =w add %x, 1     # %x 被重新赋值！
    %y =w sub %x, 1
    jnz %y, @loop, @end
@end
    ret %x
```

这意味着前端开发者不必处理 phi 指令，可以直接使用类似普通三地址码的写法。QBE 会内部处理"赋值只能一次"的约束。

### 3.2 内部转换为 SSA（Conventional SSA）

QBE 将输入的 IL 在内部转换为一种称为**Conventional SSA**的形式。这个过程分为两个阶段：

#### 第一阶段：mem2reg 式优化（mem.c）

QBE 的 `mem` 优化（`load.c` + `ssa.c`）将栈上变量的 load/store 模式转换为临时变量（SSA 寄存器）。例如：

```
# 输入 IL（类 C 代码模式）
@start
    %.1 =l alloc4 4    # 分配栈槽
    storew 42, %.1
@loop
    %.2 =w loadw %.1   # 从栈槽读
    %.3 =w add %.2, 1
    storew %.3, %.1    # 写回栈槽
    jnz %.3, @loop, @end
@end
    %.4 =w loadw %.1
    ret %.4
```

会被 `mem` 优化提升为：

```
@start
    %.1 =w copy 42
@loop
    %.2 =w add %.1, 1       # 直接在寄存器上操作
    %.3 =w phi @start %.1, @loop %.2
    jnz %.2, @loop, @end
@end
    ret %.3
```

这个优化类似于 LLVM 的 `mem2reg` pass，但更轻量——它只处理通过 `alloca` 分配的、不逃逸的栈变量。

#### 第二阶段：填写 phi 操作数（ssa.c）

在 `mem` 优化之后，`ssa.c` 负责正确处理控制流汇合处的 phi 指令。这个阶段确保：

- 所有可能到达 phi 的路径都有对应的值
- phi 操作数的来源与真实控制流一致

### 3.3 QBE 的整个优化管线

QBE 的处理流程（定义在 `main.c`）如下：

```
输入 IL
  → parse.c （解析为内部 IR，在控制流汇合处插入空 phi）
  → fold.c  （格式转换 + 死代码消除 + 常量传播 → 形成真正的 SSA + 折叠优化）
  → abi1    （按 ABI 拆分聚合类型的参数/返回值）
  → simpl   （简化控制流：合并空块、消除不可达块）
  → fillpreds （计算每个块的前驱表）
  → filluse   （计算每个临时变量的使用次数 nuse）
  → load.c + ssa.c （mem2reg：栈加载/存储提升为 SSA 临时变量 + phi 填充）
  → T.isel （指令选择：将 IL 指令映射为具体架构的指令）
  → fillrpo （逆后序排列，用于寄存器分配）
  → filllive （活跃变量分析）
  → fillloop （循环深度分析）
  → fillcost （计算寄存器压力分值为溢出决策服务）
  → spill    （溢出：将部分寄存器值吐回内存）
  → rega     （寄存器分配）
  → T.emit   （生成汇编）
```

其中的关键是：**`filluse` 计算 nuse** 发生在绝大部分优化之前。这意味着 QBE 是一个**一次使用计数 + 多次优化**的编译器——优化的决策很多基于预先计算好的 nuse。

### 3.4 nuse 与优化的关系

QBE 的许多优化使用了 nuse（使用计数）来判断一个临时变量是否冗余：

| 优化位置 | 利用 nuse 的方式 |
|----------|-----------------|
| `fold.c` | nuse=0 → 死代码消除 |
| `copy.c` | nuse=0 → 拷贝传播删除 |
| `T.isel` | nuse=0 → 跳过指令选择 |
| `rega.c` | nuse=0 → 寄存器分配跳过 |

**这就是 volatile 问题的根源**：nuse 在 isel 之前就计算好了。当 `filluse` 运行时，volatile load 的结果还有 1 个 use（比如要存入栈变量）。但后续的优化（copy 消除、mem 提升）可能把这个 use 也消除了，导致 isel 阶段 nuse=0，load 被当成死代码跳过。

### 3.5 φ 与 SSA

QBE 对 phi 的处理也有一个独特的设计：

```
# 输入时可以由 parser 插入空 phi
@start
@loop
    %x =w phi @start %init, @loop %x1
```

但注意：**在转换到 SSA 的过程中，phi 的填充需要精确对应控制流的跳转关系。**

如果在 QBE IL 中使用 phi，必须确保 SSA 的所有不变量都被遵守。QBE 的文档特别强调：

> "if a variable is defined by a phi it respects all the SSA invariants"

这意味着使用 phi 时，**每个前驱块都必须提供对应的参数值**，并且这些值在达到 phi 时必须是"活的"。

### 3.6 与 LLVM 的对比

| 特性 | QBE | LLVM |
|------|-----|------|
| IR 要求 SSA | **否**，允许非 SSA | 是，必须 SSA |
| 类型系统 | 轻量（仅 w/l/s/d + 子字类型） | 丰富（大量内建类型） |
| phi 填写 | 内部处理，前端可选 | 必须前端提供完整 phi |
| 内存提升 | `load.c` + `ssa.c`（简化版 mem2reg） | `mem2reg` pass（完整 SSA 构建） |
| 指令数量 | ~50 条 | ~1000+ 条 |
| 后端行数 | ~3K 行 | ~1M+ 行 |
| 输出 | GAS 风格汇编 | 汇编、目标文件等多种 |

---

## 4. 架构差异：SSA 在各后端中

QBE 目前支持 4 个后端：

| 目标 | 后端代码 | 寄存器分配差异 |
|------|----------|---------------|
| amd64_sysv | amd64/ | 16 个通用寄存器 |
| amd64_apple | amd64/ | 同 amd64_sysv，ABI 不同 |
| arm64 | arm64/ | 31 个通用寄存器 |
| rv64 | rv64/ | 32 个通用寄存器 |

**SSA 的基础设施在所有后端之间是共享的**——`fold.c`、`copy.c`、`load.c`、`ssa.c`、`spill.c`、`rega.c` 这些 pass 都被所有后端共用。只有 `isel.c` 和 `emit.c` 是后端特定的。

这意味着：在 IL 层面的 SSA 转换和优化对所有架构是等价的，产生的差异仅在于指令选择和汇编输出阶段。

---

## 5. 实例：从 C 到 SSA 再到汇编

以 `volatile_poll_status` 为例：

**C 源码：**
```c
volatile int *mmio = (volatile int *)0x10000000;
int volatile_poll_status(void) {
    int s;
    s = *mmio;
    s = *mmio;
    return s;
}
```

**QBE IL（cproc 输出）：**
```llvm
function w $volatile_poll_status() {
@start.1
    %.1 =l alloc4 4          # 栈分配 s
@body.2
@do_body.3
    %.2 =l loadl $mmio       # 取 mmio 地址
    barrier %.2              # 内存 barrier（地址参数）
    %.3 =w loadw %.2         # 第一次 volatile 读
    barrier %.3              # DCE barrier（结果参数，防消除）
    storew %.3, %.1          # s = *mmio
    %.4 =l loadl $mmio       # 重新取 mmio 地址
    barrier %.4
    %.5 =w loadw %.4         # 第二次 volatile 读
    barrier %.5
    storew %.5, %.1          # s = *mmio（覆盖第一次）
    %.6 =w loadw %.1         # 读 s
    ret %.6
}
```

**内部优化后的 SSA：**

这里的优化顺序：

1. **mem 优化**：`%.1` 上的 store/load 被提升为临时变量
   - `%.7 =w phi ...` 代替 `loadw %.1`
   - `storew` 变为 `copy` 到临时变量
2. **copy 消除**：连续对同一变量的 copy 被消除
3. **fold 常量折叠**：不适用（地址不确定）
4. **isa 指令选择**：选择对应的具体汇编指令
5. **rega 寄存器分配**：分配具体寄存器

**最终 x86-64 汇编：**
```asm
volatile_poll_status:
    pushq %rbp
    movq %rsp, %rbp
    movq mmio(%rip), %rax    # 取 mmio 地址
    movl (%rax), %eax        # 第一次 volatile 读
    movq mmio(%rip), %rax    # 重新取 mmio 地址
    movl (%rax), %eax        # 第二次 volatile 读
    leave
    ret
```

---

## 6. 常见问题

### Q: QBE 的 phi 和 LLVM 的 phi 一样吗？

基本语义一样，但 QBE 对 phi 的约束更宽松——前端可以不使用 phi，QBE 会从内存操作中自动推导。

### Q: QBE 如何区分"前端没写 phi"和"前端写错了 phi"？

QBE 不区分。它优化时假设如果前端写了 phi，就遵守 SSA 约束。如果前端没写 phi，它会用 `mem` 优化来自动处理，或者接受非 SSA 代码。

### Q: 为什么 QBE 选择"允许非 SSA 输入"的设计？

两个原因：

1. **简化前端**——许多小型编译器（如 cproc）不希望引入完整的 phi 推导逻辑
2. **调试方便**——直接写 IL 测试时不用处理 phi，降低门槛

代价是 QBE 需要在内部多花一轮 `mem` + `ssa` 优化，但对 QBE 的整体体积影响可控。
