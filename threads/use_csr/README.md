# threads/use_csr/ —— 用**寄存器组**做上下文的抢占式多线程

和 `../handwr/` 是同一个东西的两种做法，差别只有一处：**现场存在哪儿**。

| | handwr/ | use_csr/ |
|---|---|---|
| 上下文 | `ctx = { pc, regs[15] }`（64 字节） | `ctx = { pc, sp_init, entry }`（16 字节，含 1 个对齐字） |
| 切换 | ISR 里 15 条 `sw` + 14 条 `lw` + 2 条 `addi` | **5 条指令、0 次访存** |
| 线程启动 | `create_task` 在栈上摆一个 64 字节的帧 | 统一的 `tm_th_init`（`rdctx` 认组号 → 查表取 sp/entry） |
| ISR 写法 | 只能是不能返回的汇编 | 直路进、直路出，C 调度器随便踩寄存器 |

15 个通用寄存器本来就住在**各自的寄存器组**里（`rtl-design/regf.v` 的「上下文维度」：
BSRAM 地址 = `{组号, 寄存器号}`），所以切上下文就是改地址高位，不用搬数据。

## 核心只有一条指令

```asm
tm_sch_entry:
	swctx	r0			// → 内核组（组 0）
	call	tm_sch_sw		// C：存 pc、清定时器、轮转、写回 iret_addr
tm_sch_exit:
	swctx	a0			// a0 = 下一个线程的组号
	iret				// 跳进 INTR_IRET_ADDR
```

`swctx r0` 展开成 `csrrw r0, r0, r0, 0`：

- `rd = r0` → 读回来的旧组号被丢弃，**一个寄存器都不写**；
- `rs1 = r0` → 写进去的新组号是 `R[r0] = 0`（`r0` 硬连线 0，每个组都是）。

所以它是**零破坏**的切组 —— 既不用 scratch 寄存器，也不用保存任何东西。
**内核固定在组 0 就是为了能用这一条**：换成别的组号就得有个寄存器装它，那点好处立刻没了。

## 线程启动：统一的 `tm_th_init`

`regf.v` 的寄存器组上电清 0（仿真里 `reset_regs` 清 512 行，板上靠 BSRAM 的
`INIT_RAM_xx`），所以新线程第一次被派出去时 `sp = 0`；而 `sp` 只能由**它自己**设
（内核在组 0 里写不进别的组 —— `regf` 的写地址是 `{当前组, 寄存器号}`）。

早先的写法是每条线程一个 2 条指令的桩（`threads_arch.asm`）。现在合并成**一个**
共用入口 `tm_th_init`（在 `tm_arch.asm` 末尾）：

```asm
tm_th_init:
	rdctx	t0			// t0 = 本组组号 = tid（"我是谁"只能这么问）
	la	t1, tcbs
	shli	t0, t0, 4		// sizeof(ctx) == 16（见 tm.h 的 _pad）
	add	t1, t1, t0
	lw	sp, 4(t1)		// sp = tcbs[tid].sp_init
	lw	t2, 8(t1)		// entry = tcbs[tid].entry（不能取 pc：pc 会被 ISR 改写）
	jr	t2
```

首次 dispatch 登记的就是它：`tm_create_task` 只填 `pc = tm_th_init` 和
`sp_init` / `entry` 三项（线程体地址由 C 传进来）。之后的每一次切换仍然是
`swctx`，一个寄存器都不用存。

⚠ `entry` **不能**借用 `pc` 存：`pc` 每次抢占都会被 ISR 改写，而 `tm_th_init`
中途被打断后还要靠 `entry` 继续。

⚠ 它同时消掉了"新线程 sp 还没设好就被中断"的窗口：ISR 不用被中断线程的 `sp`
（栈用的是内核组自己的），`tm_th_init` 自己被打断也只是续跑/重跑（幂等）。

## 栈布局

```
0x4000 ─┬─ crt0 设的内核栈顶（组 0），向下长
        │  ISR 是 swctx 到组 0 之后才用栈的，所以这段内核独占
0x3800 ─┴─ th0 栈顶（组 1）
0x3000 ─── th1 栈顶（组 2）
0x2800 ─── 再往下是代码/数据（段布局到 ~0xC4B）
```

常数在 `threads.h`（`glo_stk_top` / `task_stk_sz`），`main` 把它们传给
`tm_create_task`，首次进入时由 `tm_th_init` 装进 sp。
⚠ 栈顶必须 < 0x8000：早先的入口桩用 `li sp, imm16`（16 位**有符号**），≥ 0x8000
会变负数、sp 指到 0xFFFF_xxxx（MMIO）；现在 sp 由 `lw` 装、没这个限制，
但布局继续按低 32K 排。

## 跑起来

```bash
# 上板（产物在 build/use_csr.hex，可以直接下载）
make -C threads/use_csr
python3 tops/dbg/dbg_host.py --port /dev/ttyUSB2 \
        --prog threads/use_csr/build/use_csr.hex --no-run

# 看用户串口（CH340，pin73/74）
python3 -c "import serial,time;u=serial.Serial('/dev/ttyUSB0',115200,timeout=.2);t=time.time()
while time.time()-t<15: print(u.read(u.in_waiting or 1).decode('ascii','replace'),end='')"
```

板上实测（时间片 20ms、忙等 `1<<18` / `1<<17`）：

```
B C D A C D B C D A C D B C D A C D B
```

`th0` 出 B/A、`th1` 出 C/D，各自**严格交替**（一个字母都没丢），
数量比 **1:2** —— 正好是两条线程忙等长度的比值。字母交替 = 现场没丢
（我们的 ISR 一条寄存器都不存，全靠切组）；数量比 = 时间片确实是各自独立的。

## 仿真回归

```bash
bash test-instr/autotest/run_use_csr.sh
```

10 项全过。判据是 ctx 在两个组之间来回切、两条线程都在打印、各自字母严格交替、
两线程在时间上交错、内核占比 < 20%、全程无总线违规。

⚠ **仿真参数不能压到和一次切换同量级**：一次切换里有一次 C 调用 + 4 次 MMIO
（读写 `INTR_IRET_ADDR`、清 `TIMER0_STATUS` / `INTR_IRQS`），实测约 **380 拍**。
时间片一旦逼近这个数，CPU 就基本住在 ISR 里 —— 压到 300 拍时两条线程
400 万拍只各跑了 2 轮。runner 里用 20000 拍（≈2%）。
真要缩短时间片，先省那几次 MMIO。

⚠ runner **必须 build 到别的目录**（`BUILD=$BUILD/use_csr_sim`）。`make` 不跟踪
`CFLAGS` 变化，仿真版一旦落进 `threads/use_csr/build/`，人下次 `make` 会"无事可做"，
把仿真参数刷到板子上 —— 现象是"板子上程序行为变了但看不出来为什么"。**踩过。**

## 和 CSR 指令的关系

`swctx` / `xchctx` / `rdctx` 都是**伪指令**（`tools/assembler/src/preprocessor.c` 的
`pseudo_table`），展开成 `csrrw` / `csrr`，不占 opcode、不占微码。
CSR 0 = `CTX`，见 `doc/OPCODES.md` 的 CSR 家族与 `rtl-design/cpu_2bus_ver.v` 的「CSR 文件」。
