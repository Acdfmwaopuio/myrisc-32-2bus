# threads/ —— 最简单的多线程（两个线程 / 两颗 LED / 不同间隔）

一行 RTL 都没改。用的全是现成原语：`intr_ctrl` 的 `iret_addr`（存/取 PC）、
`iret`（跳回 + 清 `isr_running`）、定时器 ch0 的周期中断当时间片。

---

## 1. 现在能跑成什么样

```
bash threads/build.sh
python3 threads/uartrun.py threads/build/blink2.hex 10
```

板上实测（`DELAY0_LOOPS=250000` / `DELAY1_LOOPS=500000`，时间片 1ms，
**RTL 修完之后、用最朴素的 C 循环、开中断由 `iret` 自己做**）。
每颗灯翻转时**立刻**打一行 `0 on` / `1 off`，`tick=...` 那行是 task0 每个循环
打一次的体检信息（不想要就删掉 `main` 循环里的 `uart_report()`）：

```
0 off
tick=6504   LED0 period=1302   LED1 period=2566   cur=0  tcb0=00002f94  tcb1=000037ac
1 off
0 on
tick=7804   LED0 period=1300   LED1 period=2570   cur=0  tcb0=00002f94  tcb1=000037ac
0 off
tick=9104   LED0 period=1300   LED1 period=2570   cur=0  tcb0=00002f94  tcb1=000037ac
1 on
0 on
tick=10402  LED0 period=1298   LED1 period=2568   cur=0  tcb0=00002f94  tcb1=000037ac
```

* LED0 周期 ≈ **1298 ms**，LED1 ≈ **2567 ms** —— 比值 **1.978**，正是要的"1/2 速度"。
* 抖动只有 ±3 个时间片；`tcb0` 一直在变 = 上下文切换真的在发生。
  （`tcb1` 恒定是正常的：task1 的循环体栈深固定，每次都在同一点被打断。）
* **`busy_wait` 就是 C 版那句 `while (k--)`**，没有再调绕过 RTL 的 `delay_loops`。
* 想整体变速只改 `DELAYx_LOOPS`：别去缩时间片 —— ISR 每次有几百拍固定开销，
  片越小任务拿到的 CPU 越少，周期既不按比例缩、抖动还变大。

---

## 2. 走到这里踩过的**真坑**：RTL 的条件分支回边会丢 PC

### 现象

`busy_wait(N)` 写成 C 的 `volatile unsigned k = n; while (k--) {}` 时，
**实际耗时与 N 几乎无关**：

| N | 实测 | 应该 |
|---|---|---|
| 50000 | ≈ 20 个时间片 | ≈ 20 |
| 500000 | ≈ 20 个时间片 | ≈ 200 |
| 4000000 | ≈ 40 个时间片 | ≈ 1600 |

### 定位过程（`threads/repro.c` + `threads/repro_probe.s`）

1. **不用"耗时对不对"猜，直接读圈数。** `count_loop()` 是把 `busy_wait` 的循环
   加一个计数器 —— 它把**真实跑了多少圈**报回来。`done != n` 就是铁证。
   - 中断关着（不可用 `INTR_GLOBAL_EN=0`，见 §4）：完全线性，≈ 65 拍/圈。
   - 中断一开：`done` 有时只有几百圈。

2. **是不是换线程（kernel.s 的现场存取）的锅？不是。**
   把中断向量换成 `isr_trivial`（只清两个中断源、**不换线程**），
   `busy_wait` 照样提前出来 ⇒ 问题在"中断进出"本身。

3. **是不是寄存器丢了？不是。** `reg_probe` 把 12 个魔数摊在 r4..r15 上，
   提前出来时报 `bad=000` —— 寄存器一个没坏，**是 PC 走丢了**。

4. **收敛到一条指令。** 写一对**循环体完全相同、只差回边指令**的探针：

   | 探针 | 回边 | 200000 圈实测 |
   |---|---|---|
   | `mem_probe` | `bneq r13, r0, @loop`（**条件分支**直接回跳） | **只跑了 ~1300 圈** |
   | `mem_probe_j` | `beq r13, r0, @out` + `jal zero, r0, @loop`（**无条件**跳回） | **跑满 200000 圈** |

   板上输出：
   ```
   C2 mem  n=200000  cyc=253242    cnt=198659   ← 条件回边：提前出来
   C3 memj n=200000  cyc=46013511  cnt=0        ← 无条件回边：跑满
   ```

### 根因

`rtl-design/cpu_2bus_ver.v:132`

```verilog
assign cpu_pc = pc_pointing;              // → intr_ctrl 的 iret 捕获
```

`rtl-design/pcptr.v` 里 PC 本体用的是**阻塞赋值**：

```verilog
always @ (posedge clk)
  ...
  else if (branch_sign && branch_en)
    data = branch_offset;                 // ← 阻塞
```

而 `rtl-design/intr_ctrl.v:170` 用的是**非阻塞**：

```verilog
if(iret_capture)  iret_addr <= cpu_pc;    // ← 非阻塞，同一个沿
```

两个模块、同一个 `posedge`、一个阻塞一个非阻塞 —— 采样到哪个值取决于
**求值顺序**：

* **仿真（iverilog）**：`pcptr` 的阻塞写先进 active 区，`intr_ctrl` 读到**已更新**
  的值 ⇒ `iret_addr` 是对的。
* **综合出来的硬件**：两边都是触发器，各自采到**沿前的旧值** ⇒
  `iret_addr` 拿到的是分支的 **fall-through**，`iret` 于是返回到分支的下一句，
  分支等于没发生。

中断只在 `mc_mpc == 0`（指令边界）被接受，而**分支改写 PC 的微指令恰好是
该指令的最后一条** —— `mpc` 紧接着就回到 0。所以"分支之后立刻被中断"就必然
踩中这个窗口。`beq r0,r0,@self` 这种自循环每一条指令边界都踩，所以复现是确定性的。

**⟹ 这就是为什么 `test-instr/autotest/run_iret_branch.sh` 是 4/4 PASS，
板上却在丢分支。** 那个 tb 的头注释把这条链讲得一字不差，
只是它在仿真里永远看不到 —— 这正是"阻塞/非阻塞跨模块同沿"这类 bug 的经典表现。

### 现成的绕法（已在板上验证，不用重新综合）

**延时循环的回边别用条件分支，用无条件跳转。** 这就是 `threads/kernel.s` 里
新增的 `delay_loops`：

```asm
delay_loops:
dl_loop:
	addi	a0, a0, -1
	beq	a0, r0, @dl_done
	jal	zero, r0, @dl_loop	// 无条件回边：PC 这一拍就定死，中断抢不走
dl_done:
	jalr	r0, r1, 0
```

`blink2.c` 现在调它，不再用 C 版的 `while (k--)`（qbe 会编成 `bneq` 回跳）。

⚠ **这个坑只影响"条件分支直接往回跳"的循环。** `jal`/`j` 无条件跳转没问题，
所以 qbe 恰好编成 `beq 出去 + jal 跳回` 的循环（比如 `count_loop`）也是好的。
写要活过中断的循环时留意一下就行。

### RTL 修法（**已改，仿真已验**）

两处，都在 PC/iret 这条路上：

**(1) `rtl-design/pcptr.v` —— 阻塞赋值改成非阻塞。**
综合出来完全一样（就是个触发器），但**仿真语义**不一样：iverilog 里阻塞赋值在
active 区当场生效，于是同一个 posedge 上读 `pc_pointing` 的 `intr_ctrl` 会读到
**刚写进去的新值**；真实硬件两边都是触发器，采到的是**沿前的旧值**。
**这个差异把 bug 藏住了** —— 改之前 `run_iret_branch.sh` 是 4/4 PASS。

**(2) `rtl-design/cpu_2bus_ver.v` —— `cpu_pc` 给"pcptr 即将写入的值"。**

```verilog
wire [31:0] pc_next = (pc_branch && pc_branch_en)
                        ? (branch_happen ? dtmp0 : alu_res_comb)
                        : pc_pointing;
assign cpu_pc = pc_next & ~32'h3;   // 原来是 assign cpu_pc = pc_pointing;
```

判据和 `pcptr` 里那条 `data <= ...` 逐字一致，所以"中断要返回的那条指令"
和"PC 真正会变成的那条"永远是同一个。

### 仿真结果（`bash test-instr/autotest/run_iret_branch.sh`）

| | iret_addr | mem[0x3F8] | 结果 |
|---|---|---|---|
| 只改 (1)、没改 (2) | `0x00000204` | `0x00000bad` | **FAIL 2/4** —— bug 现形 |
| (1)(2) 都改 | `0x00000200` | `0` | **PASS 4/4** |

**"只改 (1)"那一行是关键**：它证明这条 tb 现在真的守得住这个 bug
（在此之前它是"假 PASS"），也证明根因判断正确 —— 硬件上丢的正是分支目标。

端到端（`bash test-instr/autotest/run_repro.sh`，定时器 + 上下文切换 + C 代码）：

```
D nop  : done=300  cyc=24156        <- isr_trivial 下 count_loop 跑满
A busy : cyc=120274                 <- C 版 busy_wait
B count: done=300  cyc=146461  tick=122
E mem  : cyc=93726  cnt=0           <- 条件分支回边的 mem_probe 跑满
reg_probe 快照全对  cnt=0 bad=0
REPRO RESULT: PASS   (5/5)
```

⚠ **这个判据对仿真参数是敏感的**（2026-11 排查时钉下来的）：定时器周期
`TICK_CYCLES` 必须**明显大于**中断进入+ISR+iret 的拍数（`isr_trivial` 实测
239 拍）。旧默认 `TICK_CYCLES=200` 比它还短 —— ISR 还没退出定时器又到期，
iret 之后中断立刻 pending，前台**每条指令**都被打断一次：所有阶段读数全是 0，
看上去像"程序根本没跑"。`NLOOP` 则受 tb 的 `MAXC=700000` 限制（调度器 ISR
开着时每圈 ≈1.5k 拍），2000 圈会超时、同样表现为"A/B/E 全 0"。
现在 runner 的默认值是 `TICK_CYCLES=1200`、`NLOOP=300`（总拍数 ≈445k）；
上面那组数字就是这一组参数下的实测。细节见 `run_repro.sh` 里那段注释。

改了 RTL 之后跑过的回归（都在 `test-instr/autotest/`）：

| 脚本 | 结果 |
|---|---|
| `run.sh` | 19/19 |
| `run_br.sh` | 12/12 |
| `run_jmp.sh` | 9/9 |
| `run_intr_cpu.sh` | 9/9 |
| `run_iret_branch.sh` | 4/4 |
| `run_repro.sh` | 5/5 |
| `run_blink2.sh` | 8/8 |

### `run_blink2.sh` 之前"从来没绿过"的真正原因

不是 LED 节奏不对，是**仿真里根本没有 UART**：`rtl_srcs.sh` 那份清单不含
`devices/std-uart/*`（`soc_v2.v` 只在 `ifdef USE_USART` 时才例化它，而这些
runner 都不定义那个宏）。于是 `UART_STAT` 落到北桥的未译码空洞、**读回恒 0** ——
`uart_putc` 里的 `while (!(UART_STAT & TX_READY))` **永远出不来**，task0 在第一次
`uart_report()` 就死住，灯只翻一次。

修法：仿真编译带上 `-DUART_NO_TX=1`（`uart.h` 里那一支把 `uart_*` 全变成空操作）。

顺带修的两处 tb 毛病：
* 原来钉的是**绝对拍数**（`EXP0=800`），而那取决于 `delay_loops` 的 CPI，换个
  编译器就变。现在改成钉**周期之比**（`LED1_LOOPS : LED0_LOOPS` = 2:1）+
  各自周期恒定 —— 这两条才与实现无关。
* `t[0]` 是 `main` 里那次"四颗灯全灭"的初值写入，**不是翻转**；原来的 min/max
  和比值统计都把它算进去了。现在周期统计从 `i=2` 起，比值比的是**均值**
  （延时只有一两个时间片时，单看一对会被"时间片量化"带偏）。

现在：LED0 均值 69596 拍、LED1 均值 125341 拍，比值 1.80（容差 15%）✓

### 新比特流上板实测（同一块板、同一个程序）

`threads/repro.c` 里 `C2 mem`（条件分支回边）和 `C3 memj`（无条件回边）
是**同一条循环、只换回边指令**，所以这一对的前后对比就是最干净的判据：

| 测试 | 旧比特流 | 新比特流 |
|---|---|---|
| `D2 bus`（C 版 `busy_wait`） | `cyc=7266   nop=3` ← 只跑几十圈 | `cyc=1426041  nop=528` ✓ |
| `D3 mem` | `cnt=19819` ← 没跑完 | **`cnt=0`** ✓ |
| `D4 reg` | `cnt=00004dd3` ← 没跑完 | **`cnt=0  bad=000`** ✓ |
| `A busy n=20000` | `cyc=4879   tick=2` | `cyc=5151921  tick=1908` ✓ |
| `B count n=200000` | `done=200000` | `done=200000` ✓ |
| `C1 reg n=200000` | `cnt=00030d37` | **`cnt=00000000`** ✓ |
| `C2 mem n=200000` | `cnt=198659` ← **坏** | **`cnt=0`** ✓ |
| `C3 memj n=200000` | `cnt=0` | `cnt=0` ✓ |

**`C2` 和 `C3` 现在行为一致了** —— 条件分支回边不再丢 PC。

LED 演示（`blink2.hex`，C 版 `busy_wait`）虽然不能在板子上自动量，
但串口上报的 period 已经说明一切：

```
tick=1300   LED0 period=1298   LED1 period=0
tick=2598   LED0 period=1300   LED1 period=2568
...
tick=38970  LED0 period=1298   LED1 period=2570     比值 = 1.978
```

修之前同一个程序报的是 `LED0 period≈20`（且**不随 DELAY 变**）—— 现在
`DELAY0_LOOPS : DELAY1_LOOPS = 250000 : 500000` 真的变成了
`1298 ms : 2567 ms`。
综合之后 `threads/repro.c` 应该显示 `C2 mem` / `C3 memj` 都归零，
`blink2` 也可以换回 C 版的 `while (k--)`（现在用 `delay_loops` 是为了绕开旧 RTL）。

---

## 3. 文件

| 文件 | 作用 |
|---|---|
| `mmio.h` | SoC 的 MMIO 寄存器表（**唯一一份地址真相**） |
| `kernel.s` | `sched_start` / `sched_entry` / `restore_tail` / `delay_loops` |
| `blink2.c` | 两颗 LED、两个线程、不同间隔 |
| `build.sh` | cproc → qbe → as → ld 一条龙。`NAME=` / `SRC=` / `ASM=` 可换程序 |
| `uartrun.py` | 清外设 → 下载 → 读用户串口（会自动暂停占用串口的 putty） |
| `repro.c` + `repro_probe.s` | §2 的最小复现（**上板**版） |
| `repro_sim.c` | 同一问题的仿真版（见 §6 的状态说明） |

---

## 4. 几个必须知道的坑

### DM 的 RESET **不复位外设**

`tops/dbg/dbg.v:43` 文件头写着 `0x32 RESET flags[0]=1 → 连从机一起复位`，
但实现里 `cmd_addr[0]` 只被 `OP_HALT` 用过，**没有 `slave_rst` 这根线**。
于是 `--prog` 的 RESET **只复位 CPU**，上个程序留在 `intr_ctrl` / 定时器里的
状态原样留给新程序：新程序在 `main` 还在用自己的栈时就会吃一个中断，
**确定性死住**（现象：灯全灭、串口一个字都没有）。
`uartrun.py` 下载前会先写这 5 个字节，绕过去：

```
0xFFFFF000 = 0      INTR_GLOBAL_EN
0xFFFFF004 = 0      INTR_ISR_EN
0xFFFFF00C = 0xFF   INTR_IRQS (W1C)
0xFFFFEC00 = 0      TIMER0_CTRL
0xFFFFEC10 = 0      TIMER1_CTRL
```

根治要在 RTL 里把 `flags[0]` 实现成真的从机复位（要重新综合）。

### `INTR_GLOBAL_EN = 0` **不能当临界区**

它是**全局**的，不跟着线程走。在关着的那几拍里被定时器抢占，切过去的线程就
带着"关中断"的状态醒过来，而且永远等不到下一个 tick 把它换回来 —— 整台机器
静默死掉。`repro_sim.c` 的第一版就是这么写的，仿真里当场死住。
要"不被打断"，宁可**忙等一小段**，或者用 `isr_trivial` 那种不换线程的 ISR。

### 开中断由 `iret` 自己做（`0x3E4`）—— 不在线程里，也不在跳板里

**结论**：`iret` 除了跳回 `iret_addr`，还顺手把中断使能换成 `intr_ctrl` 的
`iret_glb_en`（MMIO **`0x3E4`**，复位值 **1**）。

于是**没有任何软件需要写这个寄存器**：`main` 不写、内核恢复路径不写、线程体更不写。
线程体是纯粹的循环，`blink2.c` 里连 `INTR_GLOBAL_EN` 这个词都不出现。
只想给某个线程派"关着中断跑"时，才在它的 iret 之前把 `0x3E4` 写 0。

#### 为什么必须这样 —— "开中断"和"进线程"之间原本是敞着的

中断被受理那一拍，`intr_ctrl` 把 **`cpu_pc`（即将执行、还没执行的那一条）** 记进
`iret_addr`；`sched_switch` 再把它当成"这个线程的返回地址"存进 TCB。而 `iret` 跳的是
**`iret_addr` 这个硬件寄存器**，不是帧里的 pc 槽 —— 线程"返回到哪儿"完全由被捕获得
那一拍决定。

所以只要"开中断"是**自己拿 `sw` 写 `GLOBAL_EN`**，那条 `sw` 无论放在哪儿，它到"真正
进线程"之间都敞着几拍：

| 写在哪 | 窗口里恰好来一个 tick，会怎样 |
|---|---|
| task0 第一条语句 | 还行（栈顶/寄存器都已经就位），但线程代码里混进了调度器的事 |
| `sched_start:` / `restore_tail` 的 `iret` 前一条 | **挂**：记下的是**跳板里的 PC**，线程下次被切回来会从跳板中间接着跑 |
| `main` 里 `sched_start` 之前 | **挂**：main 的现场被存成 `tcb[0]`，task0 顶着 main 的栈起来 |

第二行是真会死的：`restore_tail` 被"执行第二遍"，最坏情况记到的正是那条 `iret` 自己，
PC 永久停在那儿，这个线程一动不动（中断照来、另一个线程照跑）。

仿真里是**确定性复现**的（`run_blink2.sh` 把时间片压到 4000 拍，而 main 的初始化就不止
4000 拍 —— 走到"开中断"那一条时定时器早就过期）。在 `restore_tail` 里插探针能看到：

```
[ISR#1] captured_pc=0x082c   ← restore_tail 里的 `lw r15,-4(sp)`
[ISR#3] captured_pc=0x0830   ← 那条 `iret` 本身
```

现象是 **LED0 全程一次都不翻**（task0 从没跑起来）、LED1 正常，tb 4 PASS / 4 FAIL。
同一份代码在真板子上却是好的 —— 时间片 27000 拍、main 初始化只有几百拍，窗口错开了。
**"上板能跑、仿真必挂"就是这类竞态的典型长相。**

#### `0x3E4` 为什么没有窗口

写 `0x3E4` **只改一个"待生效值"**，此刻 `isr_global_en` 还是 0（复位值），中断根本
不可能被受理 —— 什么时候写、写几条都随意，跳板里也可以写。真正生效推迟到 `iret`
那一拍：

```verilog
// intr_ctrl.v：与 CPU 里 isr_running<=0 是**同一个沿**
if(iret_restore) isr_global_en <= iret_glb_en;
```

也就是说"恢复中断使能"和"跳回线程 PC"是同一条指令、同一个沿做的事 —— 这正是
RISC-V 的 `mret`（恢复 `mstatus.MIE`）和 ARM 的异常返回（恢复 `PRIMASK`）替软件做的。
`iret_restore` 与 `iret_capture` 一样必须**组合直通**，不能打拍。

#### 为什么是"加一根输入"而不是"让 iret 微码去写寄存器"

iret 的微码现在是**一行、一拍、不碰总线**：

```
`alu_op_nop` & `abus_sel_iret_addr` & `pc_branch_j` & pc_branch_en;
```

让它自己写寄存器就得发一次内存总线写（像 `sw` 那样 `mc_wait_req_ready` → 发请求 →
`mc_wait_req_done`），于是还要：给 `abus` 加一条 `0xFFFFF000` 常量源、给 `bbus` 加一条
常量 1（现在只有常量 4）、iret 从 1 拍变 3 拍、再同步改微码打包/解码脚本。

改用一根输入之后：**微码一个字没动**，`intr_ctrl` 多 1 个输入 + 1 个寄存器 + 1 条 if，
CPU 只是把已有的 `iret_pending` 引出去（它本来就在清 `isr_running`），`soc_v2` 连一根线。

#### 兼容性：复位值**必须是 1**，不能是 0

这条踩过一次，记下来：`iret_glb_en` 第一版复位成 0，结果**每一次 iret 都把中断关掉**
—— 能执行到 `iret` 的程序，`isr_global_en` 本来就是 1（否则中断根本进不来），所以
"恢复成 1"对老程序是**恒等操作**；而恢复成 0 等于"每个 ISR 只放行一次中断"。
现象：`run_intr_cpu.sh` 从 9/9 掉到 5/9，程序走完第一个 ISR 就再也进不来。

复位成 1 之后：`INTR_GLOBAL_EN`（`0x00`）的"立刻生效"语义原样保留（写 0 关、写 1 开），
老程序（自己写 `0x00` 开中断那批）行为一模一样，只是现在不再需要有人去写它了。
（`repro.c` / `repro_sim.c` 里 task0 开头那句 `INTR_GLOBAL_EN = 1` 也因此仍然有效。）

### 用户串口是独占的

`/dev/ttyUSB2`（CH340，接 pin73/74）。tty 层多个读者互相抢字节：只要还有别的
程序开着它（最常见是手动开的 putty），脚本就只能捡到零星残句 —— 现象是
"程序明明在跑，串口一行都收不到"。`uartrun.py` 会把占用者 **SIGSTOP**（不是
kill）跑完再 SIGCONT。

### C ABI 的寄存器号（写汇编时必须用对）

唯一真相是 `tools/assembler/src/abi_regs.h`：

```
zero=0  ra=1  sp=2  gp=3  tp/t3=4
a0=5    a1=6  a2=7  a3=8
s0=9    s1=10 s2=11 s3=12
t0=13   t1=14 t2=15
```

**参数在 a0=r5 / a1=r6，不是 r10/r11。** `repro_probe.s` 的第一版就按 RISC-V 的
习惯当成 r10/r11 写了，结果循环计数器取到调用者的 `s1`、快照指针取到垃圾地址
（现象：`g_snap` 全是 0、`bad=fff`）。

### 中断里的清理顺序

先 `TIMER0_STATUS`（撤电平）再 `INTR_IRQS`（清粘滞挂起位），**不能反**。
定时器的 `irq = IE && EXPIRED` 是电平且粘滞的，反过来写会在清挂起位的那一拍
被重新置起来，`iret` 后立刻重入。参考实现：`test-instr/autotest/timer_cpu.asm:124,127`。

### LED 不能整寄存器取反

`led[0..3]` 镜像 `gpio_odr[3:0]`，而 `ODR0[7:4]` 是 LCD_DEN + I2S 三根线。
仓库的 GPIO 没有置位/清位寄存器，也没有原子指令，所以"谁写 ODR"必须唯一：
**只有 ISR 写**（`led_publish`），任务只改自己那一格内存。

---

## 5. 帧偏移表（改一边必须改另一边）

`kernel.s` 的 `sched_entry`/`restore_tail` 和 C 侧 `struct ctx` 是同一张表：

| 偏移 | 内容 |
|---|---|
| `framep+0x00` | pc —— **C 独占**，汇编完全不碰这个槽 |
| `+0x04 .. +0x3C` | r1..r15（`4*N`） |
| 恢复后的 sp | ≡ `framep + 64`（那条 `addi sp,sp,64` 用的是 sp 本身，不是 `framep+0x08`） |

pc 放在 slot 0 是因为偏移取 `4*N` 顺手空出了 r0 那一格，于是现场正好 64 字节。
`create_task` 令 `framep = 栈顶 - 64`，恢复后 sp 就正好是栈顶。

---

## 6. 关于 `repro_sim.c` / `repro_tb.v` / `run_repro.sh`

仿真版现在是**绿的**（5/5，见 §2 末尾），而且它就是在 RTL 上验证 §2 修法的那条
端到端回归：`mem_probe` 用的正是"条件分支回边"，修的之前之后差别就在它身上。

几个用起来要注意的地方（都是踩过的）：

* **时间常数要配平。** 每次时间片进来一趟 ISR 在仿真里要 ~900 拍，所以
  `TICK_CYCLES` 给小了 CPU 就 90% 在 ISR 里，跑得极慢。用 `NLOOP=300
  SIM_DEFS="-DTICK_CYCLES=2000 -DNLOOP=300"` 跑，几十秒就能出结果。
* **符号地址由 runner 现从 map 里取**（`R` / `g_snap` / `g_tick` / `g_memctr`），
  链接一改就跟着变 —— 别在 tb 里写死。传给 tb 用**十进制**：iverilog 的
  `$value$plusargs("%h", integer)` 对 `0x` 前缀不可靠，解析失败会把变量留成
  `x`（现象：RAM 全读成 `x`，看起来像没加载镜像）。
* **必须 `cd` 到仓库根**再跑 vvp：`mcode_ctrl_v2.v` 里是
  `$readmemh("./data/mcode_init.hex")`，工作目录不对就整台 CPU 全是空微码。
* 轨迹只记前 20000 行（`repro_trace.log`），否则几万行 `$fdisplay` 比仿真本身还慢。
