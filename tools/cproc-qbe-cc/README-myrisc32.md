# myrisc32 C 工具链（cproc → QBE → 汇编器）

这个目录是本项目用的 C 工具链，**它现在就在仓库里**（以前被 `.gitignore` 整块排除，
理由是"自带独立 .git 的第三方仓库"；但那样 `myrisc32/` 这个**本项目自己写的目标
后端**的修改就没有任何地方会记住）。它自己的 14 个提交已用 subtree 式合并并入主仓库。

| 组件 | 目录 | 说明 |
|---|---|---|
| cproc | `cproc/` | C 前端（第三方，Michael Forney） |
| QBE | `qbe-1.2/` | 优化 + 后端框架（第三方，Quentin Carbonneaux） |
| **myrisc32** | `qbe-1.2/myrisc32/`、`cproc/` | **本项目自己写的目标后端**（寄存器、ABI、指令选择、发射） |

## 怎么用

```bash
# 编译并运行 C 版的 DMA 端到端测试（一条命令跑通全链条）
bash test-instr/autotest/run_dma_c.sh
```

它内部就是：

```bash
cproc -emit-qbe prog.c -o prog.ssa
qbe            -o prog.asm prog.ssa
myrisc32-none-abi-as -i prog.asm -o prog.hex -f hex
python3 tools/hex2words.py prog.hex prog_words.hex   # 宽 RAM 要字级 hex
```

或走根 `Makefile` 的 `make full_c_compile main_src=path/to/file.c`。

> ⚠ **源码改了必须重编 qbe**（`make -C tools/cproc-qbe-cc/qbe-1.2`），否则用的是旧
> 二进制。`run_dma_c.sh` 每次都会 make。**一定重编**这件事踩过一次：
> 栈顶那处改动在源码里，但二进制是旧的，结果是"能跑、一用栈就错"。

## 从上游拿到之后，本项目在 myrisc32 后端上改过什么

这些修复**都已经在源码里**了（不是补丁）。列出来是因为它们每一个都对应一个
"症状很迷惑"的坑，值得记住。

### 1. crt0 由**文件**配置，不硬编码（`myrisc32/crt0.s`）

crt0（设栈顶 + 跳 `main`）**不再写死在编译器里**，而是从模板文件原样插进生成的
汇编最前面：

```
MYRISC32_CRT0=tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s
```

- 环境变量 `MYRISC32_CRT0` 指定模板路径；**设了却打不开会直接报错**，不静默
  退回默认值（静默退回正是这几天反复踩的那类 bug）。
- 不设时用一份内容相同的内置兜底，好让 `qbe` 单独跑时也能出程序。
- 仓库里的构建都会设它（`run_dma_c.sh`、根 `Makefile` 的 `full_c_compile`），
  所以**以那个文件为准**。

**为什么这么做**：栈顶是**内存图的属性，不是编译器的属性**。当前内存图
（`doc/dma-design.md` §3）下 RAM 只有 `0x0000_0000-0x0000_7FFF`，所以栈顶必须是
`0x4000`（block0 顶端，栈向下生长）。改成文件之后：

> 内存图一变，**只改 `myrisc32/crt0.s` 一行** —— 不用改 C 源码、不用重编 qbe
> （改完记得**重新编译程序**，因为 crt0 是编译期插进去的）。

三个坑（都写在 `crt0.s` 顶部）：

1. `lui X` 的语义是 **`X << 12`**，所以 `0x4000` 要写 `lui sp, 0x4`；
2. **绝不能指向未分配空洞**（比如旧的 `0x10000`）：北桥对未译码地址是"静默成功"
   （`done=ready=1`），栈读写不报错、只是全部丢失 —— 症状是"能跑，但函数一用栈
   就算错"；
3. 汇编器**没有 `.set`/`.equ`**（只有 `.org`/`.text`/`.data`/`.byte`/`.word`/
   `.globl`），所以没法在 `.s` 里定义 `__stack_top` 这样的符号让链接器解析 ——
   值只能由编译器发射，**但可以从文件读**。这就是为什么做成"模板"而不是"符号"。

### 2. `Ocopy` 从栈槽取值不能 `goto Table`

原来写的是：

```c
case RSlot:
    i->op = Oload;
    fixmem(&i->arg[0], fn, f);
    goto Table;          /* ← 跳到 omap 表格查找 */
```

而 **`omap` 表里没有任何 load 条目**（load 是在 `case Oload` 里单独发的），所以这条
路必然 `die("no match for load(w)")`。

**症状**：只要 C 函数有局部变量溢出到栈槽就编不过。现有的小例子
（`devices/usart/*.c`）不溢出，所以一直没暴露。修法：直接发 `lw rd, sp, off`。

### 3. `extsw` / `extuw` 不能空实现（会静默错值）

```c
case Oextsw:
case Oextuw:
    /* 32-bit target: no-op */
    break;
```

32 位目标上语义确实恒等，**但这条指令仍然定义 `to`、使用 `arg0`** —— 寄存器分配器
就是按这个数据流分配寄存器的。不发指令 = `to` 那个寄存器**从来没被写过**，后续
使用者读到的是垃圾，而且往往被分配成跟别的活值同一个寄存器（于是"看起来就是
那个值"）。

**症状**：C 里 `a[i]` 的 `i` 是 `int`、地址计算要 `long`，正好走 `extuw` ——
下标被算成了源数据常量。修法：发一条 `mv %=, %0`。

### 4. 常数移位要走 `shli`

汇编器的 `shl` **只收寄存器**（立即数形式是 `shli`）。而 omap 里
`{ Oshl, Ki, "shl %=, %0, %1" }` 遇到常数移位量会发 `shl rd, rs, 2` → 汇编器报
`错误：期望寄存器 (opcode=21 shl)`。修法：`Oshl` 的 `arg[1]` 是常数时发 `shli`。

### 5. 强度削减：把"乘以 2 的幂"削成左移（`isel.c`）

乘除单元在 `rtl-design/alu.v:62` 被 `` `ifdef USE_MULDIV `` 整段裁掉，而**默认
构建不带这个开关**（板级也一样），此时 `mulu` 算出来的是垃圾。而 C 里最常见的
那处乘法就是**指针下标** `a[i]`（`int *`）＝ "i 乘以 4"。

移位器不受那个开关管，所以把 `mul x, 2^n` 削成 `shl` 是**零硬件代价**的。

- **为什么放在 `isel.c` 而不是 `emit.c`**：emit 之前 `fixarg()` 已经把常量物化成
  `li t0, C` + 一个寄存器操作数了（`qbe-1.2/ops.h` 里 mul 的 `V(0)`），那时候
  看不到"常量是几"，做不了幂次判断。
- ⚠ **判据必须用 `rtype(rx) == RTmp`，不能用 `isreg(rx)`**：`util.c` 的 `isreg` 是
  `rtype(r) == RTmp && r.val < Tmp0`，只认**物理寄存器**；isel 阶段操作数还是
  临时（`Tmp*`），用 `isreg` 会永远为假、这条削减**静默失效**。

## ⚠ 乘除法的现状

| 写法 | 生成 | 默认构建（不带 `USE_MULDIV`） |
|---|---|---|
| `a[i]`（`int *`）、`i * 4`、`i * 2` | `shli` | ✅ **能用**（第 5 条削成移位） |
| `i * 3`、`i * 10`、`/`、`%` | `mulu` / `divu` | ❌ 算出垃圾 —— 必须给构建加 `-D USE_MULDIV` |

仿真加在 `iverilog`，板级加在 `user_flags`（例如
`make user_flags="-D USE_MULDIV"`）。

## 其他已知情况

| 事项 | 说明 |
|---|---|
| `make test_c_language` | 它用的 `tools/tcc-src/myrisc32-none-abi-tcc` **不存在**，那条路是死的（走的是另一个编译器）。用 `full_c_compile` 或 `run_dma_c.sh`。 |
| `qbe-1.2/minic/mcc`、`cproc/*.qbe` 等 | `minic` 只用 amd64 后端，与本目标无关；`cproc/test/*.qbe` 是 cproc 测试套件的**金标准**，要留着。 |
| `qbe-1.2/myrisc32/tools` | 指向 `../../..` 的符号链接。 |
