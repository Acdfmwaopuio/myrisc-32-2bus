# C 工具链的补丁（cproc / qbe 的 myrisc32 后端）

## 为什么补丁存在这里

`tools/cproc-qbe-cc/`（cproc 前端 + qbe 后端 + 本项目自己写的 `myrisc32` 目标）
**被根 `.gitignore` 整块排除**：

```
# 外部工具链：自带独立 .git 的第三方仓库(cproc / qbe / doc)，不入库
tools/cproc-qbe-cc/
```

问题是：它**既不在主仓库里、也不是一个独立 git 仓库**（`cproc/` 和 `qbe-1.2/`
底下都没有 `.git`）。也就是说，对 `myrisc32` 后端的任何修改**没有任何地方会记住**——
改完只在本地工作区，换台机器就没了。

所以后端的修复以**补丁**形式存在这里。`myrisc32/` 是本项目**自己写的**目标后端
（不是第三方代码），按理应该入库；要不要把这一小块从 `.gitignore` 里放行，
是个需要拍板的仓库结构决定，本次没有擅自改。

## 怎么用

在**仓库根**依次执行：

```bash
for p in tools/cproc-qbe-cc-patches/000*.patch; do patch -p1 < "$p"; done

# ⚠ 务必重编 qbe —— 源码改了不重编等于没改
make -C tools/cproc-qbe-cc/qbe-1.2
```

四个补丁都验证过：从"全部未修"的原始态按序打完，与当前工作区的
`myrisc32/emit.c` 与 `myrisc32/isel.c` **逐字节一致**。

自动化的入口是 `bash test-instr/autotest/run_dma_c.sh` —— 它每次都会
`make -C tools/cproc-qbe-cc/qbe-1.2`（源码比二进制新就重编）。

## 0001：crt0 的栈顶写死在 `0x10000`

**现象**：C 程序能跑，但"函数一用栈就算错"。

**原因**：`myrisc32/emit.c` 里 crt0 的 `lui sp, 0x10` 是硬编码的 → sp = `0x10000`。
而新内存图（`doc/dma-design.md` §3）里 RAM 只有 `0x0000_0000-0x0000_7FFF`，
`0x10000` 落在**未分配空洞**里。北桥对未译码地址是"静默成功"
（`done=ready=1`），所以栈读写**不报错、只是全部丢失** —— 这正是最难查的那类。

**修法**：改成 `lui sp, 0x4`（sp = `0x4000` = block0 顶端，栈向下生长）。
注意 `lui X` 的语义是 `X << 12`。

## 0002：`Ocopy` 从栈槽取值时 `die("no match for load(w)")`

**现象**：**只要 C 函数有局部变量溢出到栈槽就编不过**，qbe 直接死。

**原因**：`emit.c` 的 `Ocopy` 分支写的是

```c
case RSlot:
    i->op = Oload;
    fixmem(&i->arg[0], fn, f);
    goto Table;          /* ← 跳到 omap 表格查找 */
```

而 **`omap` 表里没有任何 load 条目**（load 是在 `case Oload` 里单独发的）。所以这条
路必然 `die`。

**修法**：直接发 `lw rd, sp, off`。

**为什么一直没暴露**：现有的 C 例子（`devices/usart/*.c`）都太小、局部变量不溢出；
`dma_e2e.c` 有 6 个局部变量，一写就死。

## 0003：`extsw` / `extuw` 的空实现，以及常数移位没有 `shli`

**(a) `extuw`/`extsw` 什么都不发（这是个静默错值的 bug）**

```c
case Oextsw:
case Oextuw:
    /* 32-bit target: no-op */
    break;
```

32 位目标上"扩展到 32 位"确实语义恒等，但**这条指令仍然定义 `to`、使用 `arg0`**——
寄存器分配器就是按这个数据流分配寄存器的。不发指令 = `to` 那个寄存器**从来没被
写过**，后续使用者读到的是垃圾（而且往往被分配成跟别的活值同一个寄存器，于是
"看起来就是那个值"）。

**症状**：C 里 `a[i]` 的 `i` 是 `int`，地址计算要 `long`，正好走 `extuw` ——
结果下标被算成了源数据常量。**修法**：发一条 `mv %=, %0`。

**(b) 汇编器的 `shl` 只收寄存器**

立即数形式是 `shli`。而 omap 里 `{ Oshl, Ki, "shl %=, %0, %1" }` 遇到常数移位量
会发 `shl rd, rs, 2` → 汇编器报"期望寄存器"。补一条：`Oshl` 的 `arg[1]` 是常数时
发 `shli`。（0004 把"乘以 2 的幂"削成 `Oshl` 时给的正是常数移位量。）

## 0004：isel 把"乘以 2 的幂"削成左移

**为什么需要**：乘除单元在 `rtl-design/alu.v:62` 被 `` `ifdef USE_MULDIV `` 整段
裁掉，而**默认构建不带这个开关**（板级也一样），此时 `mulu` 算出来是垃圾。
C 里最常见的那处乘法就是**指针下标** `a[i]`（`int *`）＝ "i 乘以 4"。

**为什么放在 isel 而不是 emit**：emit 之前 `fixarg()` 已经把常量物化成
`li t0, C` + 一个寄存器操作数了（`ops.h` 里 mul 的 `V(0)`），那时候看不到
"常量是几"，做不了幂次判断。

> ⚠ 判据要用 `rtype(rx) == RTmp`，**不能**用 `isreg(rx)`：`util.c` 的 `isreg` 是
> `rtype(r) == RTmp && r.val < Tmp0`，只认**物理寄存器**；isel 阶段操作数还是
> 临时（`Tmp*`），用 `isreg` 会永远为假、这条削减静默失效。（踩过。）

效果：`a[i]` 生成 `shli rd, rs, 2`，**零硬件代价**（移位器不受 `USE_MULDIV` 管）。

## 另外两处（不在这个目录，已经在主仓库里）

| 问题 | 在哪 | 状态 |
|---|---|---|
| `Makefile` 的 `CPROC` / `QBE` 写的是绝对路径 `/home/user/srcs/cproc-qbe-cc/...`，**那个目录不存在** → `make full_c_compile` 开箱即坏 | 根 `Makefile` | ✅ 已改成 `$(ROOT)/tools/...`，并加了"qbe 源码 → 二进制"的依赖 |
| `make test_c_language` 用的 `tools/tcc-src/myrisc32-none-abi-tcc` **不存在** | 根 `Makefile` | ⬜ 仍未修（那条路走的是另一个编译器，仓库里没有它） |

## ⚠ 乘除法的现状（0004 之后）

| 写法 | 生成的代码 | 默认构建（不带 `USE_MULDIV`） |
|---|---|---|
| `a[i]`（`int *`）、`i * 4`、`i * 2` … | `shli` | ✅ **能用**（0004 削成移位） |
| `i * 3`、`i * 10`、`/`、`%` | `mulu` / `divu` | ❌ 算出垃圾 —— 必须给构建加 `-D USE_MULDIV` |

也就是说：**数组下标不再需要乘法单元了**，但一般的乘除法仍然需要。
`dma_e2e.c` 故意用了 `a[i]` 下标来压这条路径；`run_dma_c.sh` 会静态检查生成的
汇编里没有 `mul/div`。
