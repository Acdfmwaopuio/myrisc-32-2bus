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
是个需要你拍板的仓库结构决定，本次没有擅自改。

## 怎么用

在**仓库根**依次执行：

```bash
patch -p1 < tools/cproc-qbe-cc-patches/0001-fix-crt0-stack-top.patch
patch -p1 < tools/cproc-qbe-cc-patches/0002-fix-ocopy-from-stack-slot.patch

# ⚠ 务必重编 qbe —— 源码改了不重编等于没改
make -C tools/cproc-qbe-cc/qbe-1.2
```

两个补丁都验证过：从"两道都未修"的原始态按序打完，与当前工作区的
`myrisc32/emit.c` **逐字节一致**。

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

而 **`omap` 表里没有任何 load 条目**（只有 add/sub/mul/and/copy…；load 是在
`case Oload` 里单独发的）。所以这条路必然 `die`。

**修法**：直接发 `lw rd, sp, off`。

**为什么一直没暴露**：现有的 C 例子（`devices/usart/*.c`、
`devices/virt-usart-term/*.c`）都太小、局部变量不溢出；`dma_e2e.c` 有 6 个
局部变量，一写就死。

## 另外两处（不在这个目录，已经在主仓库里）

| 问题 | 在哪 | 状态 |
|---|---|---|
| `Makefile` 的 `CPROC` / `QBE` 写的是绝对路径 `/home/user/srcs/cproc-qbe-cc/...`，**那个目录不存在** → `make full_c_compile` 开箱即坏 | 根 `Makefile` | ✅ 已改成 `$(ROOT)/tools/...`，并加了"qbe 源码 → 二进制"的依赖 |
| `make test_c_language` 用的 `tools/tcc-src/myrisc32-none-abi-tcc` **不存在** | 根 `Makefile` | ⬜ 仍未修（那条路走的是另一个编译器，仓库里没有它） |

## ⚠ 还有一个不是 bug、但会咬人的前提

乘除单元在 `rtl-design/alu.v:62` 被 `` `ifdef USE_MULDIV `` **整块裁掉**，
而**默认构建不带这个开关**（板级也一样）。

后果：C 里 `a[i]`（`int *` 的下标）要**乘 4**，而乘法算出来是 0 → 数组访问全错。

- `test-instr/autotest/dma_e2e.c` 全部用**指针自增**绕开了下标，生成的汇编里
  **0 条乘除法**（`run_dma_c.sh` 会静态检查这一点）；
- 真要写乘法，就得给构建加 `-D USE_MULDIV`（仿真加在 `iverilog`，板级加在 `user_flags`）。
