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

### 1. crt0 是一份**普通汇编输入**（`myrisc32/crt0.s`），qbe 完全不碰它

crt0（设栈顶 + 跳 `main`）**不由编译器生成**。它就是一份普通汇编，由**要出可执行
文件的那一步**当输入传进去，和别的 `.s` 一视同仁：

```sh
# 单文件直出
as -i tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s -i prog.asm -o prog.hex -f hex

# 多目标文件：各自汇编成 .mo，链接时 crt0 那个排第一
as -c -i .../myrisc32/crt0.s  -o crt0.mo
as -c -i prog.asm             -o prog.mo
ld -o prog.hex -f hex crt0.mo prog.mo other.mo
```

**为什么从 qbe 里搬出来**：qbe 是**逐翻译单元**的编译器。它原来"在每次调用的
第一个函数前面插一份 crt0"，于是一个 C 程序拆成 N 个 `.c`、编成 N 个 `.o`，就会
有 N 份 `_start`（还都带 `.globl`），链接器 `ldcore.c` 的
`check_duplicate_globals()` 直接报：

```
错误：符号 '_start' 在 'a.mo' 与 'b.mo' 里重复定义
```

后来靠"给非主 TU 设 `MYRISC32_CRT0=` 空串"绕过去 —— 那只是把这个概念错误推给
调用方补。搬到汇编输入之后：**没有环境变量、没有特判、没有空文件**，`_start` 在
谁手里一眼看得出，而且**汇编器和链接器一行都不用改**（它们本来就支持"多输入、
顺序即段序"）。

> ⚠ **顺序是硬要求**：复位向量硬连线到 0（`rtl-design/pcptr.v:35`），段基址按
> 命令行顺序分配。所以 `crt0.s` / `crt0.mo` **必须排第一**。

**为什么栈顶仍然是"配置"而不是"硬编码"**：栈顶是**内存图的属性，不是编译器的
属性**。当前内存图（`doc/dma-design.md` §3）下 RAM 只有 `0x0000_0000-0x0000_7FFF`，
所以栈顶必须是 `0x4000`（block0 顶端，栈向下生长）。放在 `crt0.s` 里：

> 内存图一变，**只改 `crt0.s` 一行** —— 不用改 C 源码、不用重编 qbe、也不用改
> 任何构建脚本（路径没变）。

三个坑（都写在 `crt0.s` 顶部）：

1. `lui X` 的语义是 **`X << 12`**，所以 `0x4000` 要写 `lui sp, 0x4`；
2. **绝不能指向未分配空洞**（比如旧的 `0x10000`）：北桥对未译码地址是"静默成功"
   （`done=ready=1`），栈读写不报错、只是全部丢失 —— 症状是"能跑，但函数一用栈
   就算错"；
3. 汇编器**没有 `.set`/`.equ`**（只有 `.org`/`.text`/`.data`/`.byte`/`.word`/
   `.globl`），所以没法在 `.s` 里定义 `__stack_top` 这样的符号让链接器解析 ——
   栈顶这个数只能**写死在文件里**。这不是缺陷：它是内存图的属性，写在一份**只有
   一处**的 `.s` 里，比藏在编译器里好找得多。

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

### 6. 16 位读写、16→32 符号扩展和算术右移
（`loaduh` / `loadsh` / `storeh` / `extsh` / `sar`）

ISA 只有 `lw/lb/sw/sb` 和**逻辑**右移，所以 QBE 里这些操作后端原来直接
`die`。2026-10 评估 uC/OS-II/III 时补上，全部用现有指令**合成**，不动 RTL：

| QBE 操作 | 合成方式 | 坑 |
|---|---|---|
| `loaduh` | 两条 `lb` + `shli/shri` 归一化 + `shli/or` 拼高字节 | 每个字节都 `<<24 >>24` 洗一遍，**不依赖 `lb` 是符号还是零扩展**（两种硬件语义下结果都对） |
| `loadsh` | 同 `loaduh`，再 16→32 符号扩展：`shri 15` / `sub r0` / `shli 16` / `or` | 有符号 `short` 读；`0x8000` 必须变 `0xFFFF8000` |
| `storeh` | 两条 `sb` + `shri 8` 取高字节 | 地址有寄存器/栈槽/全局三种形式；**全局形式**不能就地 `shri data, data, 8`（`data` 在 store 后可能还有使用者），要先压栈、用它自己的寄存器当基址、最后恢复 |
| `extsh` | `shli 16` + 符号位 / `sub r0` / `shli 16` / `or` | 原来写成 `shli 16 + shri 16` 是**零扩展**，`extsh(0x8000)` 会错成 `0x00008000` |
| `loadsb` | `lb` + 8→32 符号扩展 | **ISA 的 `lb` 是零扩展**（`doc/abi.md`），signed char 必须由后端补符号位 |
| `extsb` | 符号位 / `sub r0` / `shli 8` / `or` | 原来合成的是 `and 0xFF`（零扩展），`0x80..0xFF` 全错 |
| `sar`（常数） | `shri` + `shri 31` / `sub r0` / `shli (32-n)` / `or` | **先取符号再右移**：`to` 可能和 `src` 同一个寄存器，先移会丢符号 |
| `jnz` 常数条件 | 按常数值直接选分支目标 | 原来 `assert(isreg(...))` 在 `jnz 0` 上会挂 |
| `jnz` 条件在栈槽 | `lw gp, s0, off` 中转一次 | 同上 |

`gp` 在这里当暂存用（它在 `RGLOB` 里，寄存器分配器永远不会分配），
所以不会和活值打架。**`sar` 目前只支持常数移位量**（uC/OS-II/III 里
`>>3`、`>>8` 都是常数；变量移位量要另写，先算 `32-n` 再用寄存器移位）。

语义由 `test-instr/autotest/run_c_ops.sh` 跑整机仿真核对（24 项）——
16 位读写/符号扩展都是"能编过但可能算错"，只测编译是不够的。用例覆盖
`loadsh` 的三种地址形式（全局/栈槽/寄存器）、`storeh` 负数、`extsh` 边界
`0x8000`、`signed char` 的 `loadsb`/`extsb`（含 `-1`/`-128`/指针读）、
plain `char` 的零扩展、以及"`storeh` 之后 data 寄存器仍被使用"
（防止合成就地改坏它）。

> 注意：ISA 的 `lb` 是**零扩展**（`0x00..0xFF`），`doc/abi.md` 以前写成
> "sign_ext" 是错的（已改）。所以 `signed char` 的符号扩展必须由后端在
> `loadsb` / `extsb` 里显式合成；plain `char` 在 cproc 里是无符号的，
> 走 `loadub` / `extub`（`lb` + 零扩展），不需要额外处理。

### 7. 临时寄存器一律用 `gp`，不能用可分配的 `t0`

`emit.c` 里有几处"合成一条没有的指令"需要 scratch：`Oreqz`、`Oextsb/Oextub`、
`Oextuh`、`Oswap`。原来用 `t0` 当 scratch，但 **`t0` 是寄存器分配器会分配的
可分配寄存器** —— 一旦某个活值正好落在 `t0`，`li t0, 0xFF` 就把它踩掉，
后面再用就成了垃圾。

uC/OS-II 的 `OSTimeDly` 正好中招：`OSTCBDly = ticks` 前后那段"清就绪位"的
代码里，`OSTCBCur` 的值被分配到 `t0`，随后 `Oextub` 合成 `li t0, 0xFF` 把它
覆盖，再 `addi t0, t0, 33` 就加到 0xFF 上去了 —— 现象是任务永不阻塞（只打印
一个字母后死循环）。改成 `gp`（在 `RGLOB` 里，分配器**永远不会**分配）即可。

验证：uC/OS-II demo 板上 PASS（A/B/C/D 每 20ms 一个）、`run_c_ops.sh` 9/9、
`run_dma_c.sh` 20/20、`run_pic.sh` 4/4。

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
