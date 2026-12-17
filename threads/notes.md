# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `threads/blink2.c`

### 原第 1–37 行

> threads/blink2.c —— 两个线程、两颗 LED、**各自不同的间隔**闪烁
>
> 上板（不用重新综合，走主机下载覆盖 RAM）：
> bash threads/build.sh
> python3 tops/dbg/dbg_host.py --prog threads/build/blink2.hex --secs 30
> 预期：两颗灯以 2:1 的慢快比交替翻转，具体周期看串口上报的 period（毫秒）。
> 快慢比 = DELAY0_LOOPS : DELAY1_LOOPS。
> 验证（用户串口，pin73/74 外接 USB-TTL，115200）：
> python3 threads/uart_watch.py        # 或者任意串口终端看 /dev/ttyUSB2
>
> 仿真（把时基压小，见 test-instr/autotest/run_blink2.sh）：
> bash test-instr/autotest/run_blink2.sh
>
> 这份程序**一行 RTL 都没改**。用的是现成原语：
> * intr_ctrl 的 iret_addr（INTR_IRET_ADDR）= 保存/恢复 PC
> * iret = 跳回 + 清 isr_running（重新开中断）
> * 定时器 ch0 周期中断 = 时间片
> 文件头的设计依据见 threads/kernel.s 与 threads/README.md。
>
> 与伪代码的差别（都是"不这样就跑不起来"的差别）
> 1. save_ctx / load_ctx **不是 C 函数** —— 分别是 kernel.s 里的 save 段和
> restore_tail。C 这边只有 sched_switch（选谁），它不碰寄存器组。
> 2. ISR 是 `void`、不吃参数：硬件是**直接跳到 isr_entry**，不传任何东西。
> "当前是哪个线程"只能从全局 cur 拿。
> 3. ISR 里**必须清两个中断源**：INTR_IRQS（粘滞挂起位）和 TIMER0_STATUS
> （定时器 irq = IE && EXPIRED 是电平粘滞的）。少一个就 iret 后立刻重入。
> 4. 定时器在 main 里配好**并直接跑起来**；全局中断使能既不写 main 也不写
> task，而是由 `iret` 按 intr_ctrl 的 0x3E4 恢复（与跳回线程 PC 同一个沿）
> —— 见 main() 上面的注释与 threads/README.md §4。
> 5. led 不能写 `~led` 整寄存器取反：LED0..3 是 ODR0[3:0]，而 ODR0[7:4]
> 是 LCD_DEN + I2S 三根线。而且这是读改写，定时器抢占会落在 lw 和 sw
> 之间，所以必须关中断。
> 6. create_task 要给**各自的栈**，并造一个假现场，让新线程和"被恢复的
> 线程"走完全同一条代码路径（kernel.s 的 restore_tail）。

### 原第 48–51 行

> 两个任务的空转圈数（见 busy_wait）。**比例**决定两个灯的快慢之比。
> ⚠ 改这两个数只影响**闪烁快慢**，不影响 2:1 这个比值。
> ⚠ 别用"缩小时间片"来提速：ISR 每次要几百拍固定开销，时间片越小任务拿到的
> CPU 越少，周期既不按比例缩、抖动还会变大。要整体变速就改这里。

### 原第 59–64 行

> 线程布局（这是**内存图**，不是 MMIO —— 正数地址）
> block0 16KB：代码 + 数据从 0 往上长，栈从 STACK_TOP(0x4000) 往下长。
> ⚠ main 的栈帧在 0x3FF0 附近而且**永不释放**（它最后调 sched_start 进去
> 就不回来了），所以任务栈顶必须留在它下面，否则会互相踩。

### 原第 71–76 行

> 线程现场（**字段顺序就是 kernel.s 的帧偏移表**，改一边必须改另一边）
> pc 放在 slot 0：那个槽本来对应 r0（硬连线 0、不用存），是被"偏移取 4*N"
> 顺手空出来的，放 PC 正好 —— 于是现场是完整的 64 字节，不多不少。
> PC 走 MMIO（INTR_IRET_ADDR）而不是走寄存器组，所以**汇编完全不碰这个槽**。

### 原第 91–95 行

> 供汇编调用
> ⚠ **不要加 static**：只有非 static 函数 cproc 才会在 QBE IL 里发 `export`，
> 后端才会给它发 `.globl`，kernel.s 里那句 `jal ra, r0, @sched_switch`
> 才能跨 .mo 解析到它。加了 static 就变成链接期"未定义符号"。
> （这就是本仓库刚修好的那个跨 .mo 链接问题。）

### 原第 98–117 行

> LED：任务只改**自己那一格内存**，硬件只由调度器（ISR 里）写
> 为什么不让任务直接 `GPIO0_ODR ^= bit`：
> 两颗 LED 占的是**同一个寄存器**（ODR0 的 bit0/bit1），所以那是个
> 读-改-写，而定时器抢占可以落在 `lw` 和 `sw` **之间** —— 两个线程撞在
> 一起就丢更新。
> 仓库的 GPIO 只能整字节写，没有置位/清位寄存器，也没有原子指令，
> 所以"谁写硬件"这件事必须唯一。这里定成：**只有 ISR 写 ODR**。
>
> 于是：
> * 任务侧：`g_led_on[k] ^= 1`。每个任务只碰**自己那一格**，两个任务
> 碰的不是同一个字，所以不存在竞争（自己的读改写只会被对方打断，
> 而对方改的是另一格）。
> * ISR 侧：`led_publish()` 把两格合成一个字节写进 ODR。ISR 期间
> `isr_running` 屏蔽嵌套，所以它是原子的。
>
> ⚠ 顺带一个好处：**不再回读 ODR**。仓库里以前所有 GPIO 程序都只写 ODR、
> 只读 IDR，ODR 的回读路径从来没被用过（板上实测怀疑它读回 0，
> 见 README 的「已知问题」）。这条设计从根上不依赖它。

### 原第 125–140 行

> 串口：一条线只能一个人推
> ⚠ 本板 UART 现在有 **2047 字节 TX FIFO**（uart_dev.v 的
> `tx_ready = ~tx_fifo_full`）：`uart_putc` 只是"查 tx_ready → 写 DATA 入队"，
> 一个字节十几个时钟，"led[0] on\r\n" 这一行几 µs 就能全部入队，不用再等
> 87 µs/字节的线上时间。
> ⚠ 但**一行是多次 uart_putc**：入队过程中仍可能被定时器换走（任务每 1 ms
> 换一次），两个线程各打各的就会在**行**级别互相插进来。这个窗口现在只有
> 微秒级，"几乎必然"变成"很难碰上"；开机时 task0/task1 前后差不到 1 ms
> 就开始打第一行，仍有概率踩到 —— 保留这个标志把概率压到 0，代价几乎为零。
>
> ⚠ 这个标志不是临界区原语：`while(空); 置 1` 之间还有 2~3 拍的缝，
> 理论上两个线程能同时挤进去。要真的堵死只能关中断，而
> `INTR_GLOBAL_EN = 0` 在这个设计里是**禁用**的（见 README §4）。
> 这里只是把"几乎必然"降到"几乎不可能"，够这个 demo 用。

### 原第 155–159 行

> 灯翻转时的日志：`0 on` / `1 off`。
> `g_led_on[k] == 1` 就是"亮"（硬件是低电平点亮，但 led_publish 里已经
> 把这个反过来了，这里说的是逻辑状态）。
> ⚠ 换行用 `\r\n`：uart.h 里写了"`\n` 不会自动变 `\r\n`"，裸 `\n` 在终端上
> 是往下走但不回行首，几行之后就成了阶梯。要裸 `\n` 就改这一行。

### 原第 212–218 行

> 调度器：由 kernel.s 在**保存完现场之后**调用
> 参数 framep = 刚存好的现场帧；返回 = 下一个线程的现场帧
>
> 这一段能安全地做读改写，是因为 isr_running 在整个 ISR 期间为 1
> （硬件屏蔽嵌套中断），所以它不可打断。

### 原第 223–233 行

> ⚠ 这两条的**顺序不能反**，仓库里已跑通的参考实现是
> test-instr/autotest/timer_cpu.asm:124,127 —— 先撤电平、再清挂起位。
>
> 先清 STATUS：定时器的 `irq = IE && EXPIRED` 是**电平**的
> （hsbus_timer.v:168）。清掉它，`irq_lines[0]` 就落下来。
> 再清 irqs：此时 `irq_trig[0]` 已经不再被举起了，所以清掉就是真的清掉。
>
> 反过来写（先清 irqs、后清 STATUS）会怎样：清 irqs 的那一拍
> `irq_trig[0]` 还是 1，下一拍 `irqs <= irqs | irq_trig` 又把它置起来
> —— 而 irqs 是**粘滞**的。于是 iret 之后立刻再进一次 ISR，
> `cur` 翻两次又回到同一个线程，**两个任务永远不会真正交替**。

### 原第 261–298 行

> LED
> LED0..LED3 镜像 ODR0[3:0]（pico_dbg_top.v: `assign led = gpio_odr[3:0]`），
> **低电平点亮**。ODR0[7:4] 是 LCD_DEN + I2S 三根线，不能碰 —— 所以只能
> 异或自己那一位，不能整寄存器取反。
>
> 让出 CPU 直到过了 n 个时间片。
> ⚠ 名字不叫 sleep：它**没有**把任务从就绪队列摘掉，是"忙等 + 被抢占"。
> 因为调度器是 round-robin，另一个线程照样拿到自己的时间片，所以两个
> 线程的进度是独立的 —— 对"两颗灯不同频率闪"这个目的完全够用。
> 要做真 sleep（阻塞 + 到点唤醒）需要任务状态 + 唤醒检查，见 README。
> 延时：**纯 CPU 空转计数**，完全不看 g_tick
> 设计取舍（用户定的）：定时器只负责"到点换人"（round-robin 时间片），
> 延时就是自己转圈。两个任务各转 N 圈后翻一次灯，而每个任务只在自己那一半
> 时间片里跑，所以两个灯的**周期之比 ≈ N0 : N1**（绝对快慢由 CPU 速度和
> 时间片一起决定，想整体变速就改 LOOP 数或改定时器 LOAD）。
>
> 好处：延时逻辑里没有任何跨任务的共享状态，中断往返碰不到它。
> （之前用 g_tick 计数的版本在板上会提前返回，见 README 的「已知问题」。）
>
> ⚠ 计数器必须是 **volatile**：否则空循环会被优化掉。
>
> ⚠ 这里曾经踩过一个坑，记录一下，因为它解释了"为什么代码看着没问题、
> 灯却不对"：
>
> 以前这条循环是**跑不满**的 —— `busy_wait(500000)` 和 `busy_wait(50000)`
> 耗时几乎一样，于是"把 DELAY 调大没用、LED 周期不随参数变"。
> 查下来是 RTL 的 bug（不是这里）：被中断的那一拍如果正好是"已成立的
> 条件分支在改写 PC"，`iret_addr` 捕获到的是分支的 **fall-through**，
> `iret` 于是返回到分支的下一条指令 —— 循环提前几十~几万圈就出来。
> 定位与修法见 threads/README.md 与 rtl-design/cpu_2bus_ver.v 的 pc_next。
>
> **那份 RTL 已经修好（板上验证过）**，所以下面直接写最朴素的 C 循环即可。
> 万一要跑的是**旧的比特流**，把 `busy_wait(n)` 换成 kernel.s 里的
> `delay_loops(n)` 就行（同一条循环，回边用无条件 `jal`，中断抢不走）。

### 原第 331–353 行

> 启动
> ⚠ 配置**全都在这里做完**，包括把定时器直接跑起来。全局中断使能**谁都不用写**：
> 它由 `iret` 自己恢复（intr_ctrl 的 0x3E4，复位值就是"开"），与"跳回线程 PC"
> 同一个沿。所以本文件里没有 `INTR_GLOBAL_EN = 1`，线程体也是干净的循环。
>
> 为什么"自己写 INTR_GLOBAL_EN = 1 开中断"在哪儿写都不行
> 中断被受理那一拍，intr_ctrl 把 **cpu_pc**（即将执行、还没执行的那条）
> 记进 iret_addr，sched_switch 再把它当成"这个线程的返回地址"存进 TCB。
> 而 `iret` 跳的是 iret_addr 这个**寄存器**，不是帧里的 pc 槽 —— 线程
> "返回到哪儿"完全由被捕获得那一拍决定。
>
> 所以只要开中断的指令还在跳板（sched_start / restore_tail）里，第一次
> 受理就可能把**跳板里的 PC** 记成线程的返回地址：线程下次被切回来，
> restore_tail 先跑一遍，然后 iret 到那个跳板 PC —— 跳板被执行第二遍，
> 最坏记到的正是 `iret` 自己，PC 永久停在那儿，这个线程一动不动。
> 仿真里是确定性复现（时间片 4000 拍，走到开中断时定时器早就过期），
> 真板子上只是窗口错开了而已。探针实测见 threads/README.md §4。
>
> 交给 iret 就没有这个问题：那条指令**就是**进线程本身，它之前不存在
> "已经开了中断、人还在跳板里"的拍子。

## `threads/build.sh`

### 原第 2–28 行

> threads/build.sh —— 把一个 C 程序 + 一个汇编侧 .s 编成上板镜像
>
> bash threads/build.sh                            # 默认：blink2.c + kernel.s
> NAME=repro ASM="threads/kernel.s threads/repro_probe.s" bash threads/build.sh
> # 换程序（C=threads/repro.c）
> CFLAGS="-DTICK_CYCLES=200" bash threads/build.sh  # 仿真参数（压时间）
> OUT=/tmp/x.hex bash threads/build.sh              # 换产物路径
>
> 产物：threads/build/<NAME>.hex（字节级 hex，可直接喂 dbg_host.py --prog）
>
> 上板：
> python3 tops/dbg/dbg_host.py --prog threads/build/blink2.hex --secs 30
> —— 走主机下载（HALT -> BURST_W -> RESET），**不需要重新综合**。
>
> 为什么这里要自己走 ld，而不是像 tops/dbg/prog/*.c 那样直接扔给 --prog
> dbg_host.py 的 compile_c() 只处理**单个 .c**（cproc -> qbe -> 汇编器，
> 没有 ld 这一步）。本程序是"C 一个 .o + 手写汇编一个 .o"，必须链接两个
> 目标文件，所以这里自己走完工具链、把 .hex 交给 --prog。
> —— 这正是本仓库刚修好的那条路径：qbe 后端原来给函数标签不发 .globl，
> 跨 .mo 链接会报"未定义符号"。
>
> ⚠ 链接顺序：含 _start 的那个 .o 必须排第一。`_start` 已经标了 .globl，
> 那是解决**符号解析**的；**布局**仍由 ld 按命令行顺序排段决定，而复位
> 向量硬连线到 0。

## `threads/kernel.s`

### 原第 1–46 行

> threads/kernel.s —— 线程切换的三段汇编（**只能用汇编写**，理由见下）
>
> 和 threads/blink2.c **分开汇编成两个 .mo**，再由 ld 链在一起：
> as -c -i blink2.asm  -o blink2.mo      (qbe 产出，含 crt0 + main)
> as -c -i kernel.s    -o kernel.mo      (本文件)
> ld -o blink2.hex -f hex --map blink2.mo kernel.mo
> ⚠ 顺序不能反：含 `_start` 的那个 .o 必须排第一 —— ld 按命令行顺序排段，
> 而复位向量是硬连线到 0 的。（`_start` 已经标了 .globl，那是解决**符号解析**，
> 解决不了**布局**。）
>
> 为什么这三段不可能是 C
> * `sched_entry` / `restore_tail` 要"把 15 个寄存器整组存下来、整组装回去，
> 并且换掉 sp" —— C 没有表达这个的语法。
> * `restore_tail` **不能返回**：它装完寄存器必须以 `iret` 收尾。如果它是个 C
> 函数，编译器会在后面生成函数尾声（`lw ra` / `addi sp,sp,N` / `jalr r0,ra,0`），
> 在**新线程的栈**上把刚装好的寄存器全踩掉，然后"返回"到旧线程。
> 所以 `sched_entry` / `restore_tail` 这两条路径上**一条函数返回都没有**
> （从它们出去只走 `iret`；文件里那几条 `j label` 也不要返回地址）。
> ⚠ 例外是 `delay_loops`：它是普通函数，被 C 用 `call` 调、以 `ret` 返回，
> 和上面三段无关。（这句原来写的是"本文件里没有一条函数返回"，
> 在 delay_loops 加进来之后就不成立了。）
>
> 帧偏移表（C 侧 struct ctx 的字段顺序**就是**这张表，改一边必须改另一边）
> framep+0x00   pc          ← **C 独占**：本文件完全不碰这个槽
> framep+0x04   r1  (ra)    ← 下面 save/restore 的 15 条
> framep+0x08   r2  (sp)    ← 只写不读（恢复后的 sp 是 framep+64，不是这个值）
> framep+0x0C   r3  (gp)
> ...
> framep+0x3C   r15
>
> 偏移刻意取 4*N，好让保存/恢复各写成 15 条无脑的 `sw`/`lw`。
> 代价是 slot 0 空出来（它对应 r0，硬连线 0、不用存）—— 正好给 pc 用，
> 所以整个现场是**不多不少 64 字节**。
>
> ⚠ 恢复后的 sp ≡ **framep + 64**：`addi sp, sp, 64` 用的是 sp 寄存器本身，
> 与 `framep+0x08` 里存了什么无关（那条 `lw r2` 会被紧接着的 addi 覆盖）。
> 所以新线程只要令 framep = 栈顶 - 64，恢复后 sp 就正好是栈顶。
>
> 操作数写法：仓库汇编器两种风格都收，**顺序不一样**（parser.c:517-610）：
> RISC-V 风格（本文件用）：  lw rd, imm(rs1) / sw rs2, imm(rs1)
> 传统风格（qbe 生成的）：   lw rd, rs1, imm / sw rs1, rs2, imm
> 注意 store：括号形式是"数据在前"，三操作数形式是"**基址**在前"。

### 原第 50–76 行

> void delay_loops(unsigned n) —— 纯 CPU 空转 ≈ n 圈。**回边用无条件跳转**。
>
> ⚠ 这是给**旧比特流**用的绕法，不是必须的。
> 旧 RTL 有个 bug：中断落在"已成立的条件分支正在改写 PC"那一拍时，
> iret_addr 会捕获到分支的 fall-through，iret 于是返回到分支的下一条
> 指令 —— 循环提前出来。新 RTL 已经修好（见 threads/README.md），
> blink2.c 现在用最朴素的 C 循环，板上实测周期 1.30s : 2.57s = 1:2 ✓。
> 只有当你要跑**没重综合过的旧比特流**时才需要这个函数。
>
> 为什么 C 的 `volatile unsigned k = n; while (k--) {}` 在旧 RTL 上不行：
> qbe 会把它编成"条件分支直接往回跳"：
> _L: lw a0,-4(s0) / ... / sw a1,-4(s0) / bneq a0,r0,@_L
> 而本仓库的 RTL 有一个**已在板上定位**的缺陷（见 threads/README.md）：
> 被中断的那一拍如果正好是"已成立的条件分支在改写 PC"，
> intr_ctrl 捕获到的 iret_addr 是**分支的 fall-through**（旧值），
> iret 于是返回到分支的下一条指令 —— 分支等于没发生，循环提前出来。
>
> 对照实验（threads/repro_probe.s，同一条循环只换回边）：
> mem_probe   回边 bneq  -> 条件分支   实测 200000 圈只跑了 ~1300 圈
> mem_probe_j 回边 beq 出去 + jal 跳回 -> 无条件   实测 200000 圈跑满
>
> ⚠ **只设 a0 一个寄存器**（a0 = r5，ISR 会原样存回），所以本函数
> 不需要栈帧、也不需要保存任何东西。
> ⚠ 不要"顺手优化"成 `bneq a0,r0` 往回跳 —— 那就是上面那个坑本身。

### 原第 86–98 行

> void sched_start(struct ctx *fp)   —— 首次进入某个线程。**永不返回**。
> a0 = tcb[0]（调用者已经先把它的 pc 写进 INTR_IRET_ADDR 了）
>
> 为什么不复用 sched_entry：那一段开头要先"保存当前现场"，而此刻没有
> "当前现场"可存（启动路径没有前一个线程）。硬要复用就得伪造一个，
> 还得保证不把 create_task 刚建好的帧覆盖掉 —— 不值当，分开两条清爽。
>
> ⚠ 全局中断**不在这里开**（也不在 restore_tail 里开）：它由 `iret` 自己按
> intr_ctrl 的 iret_glb_en（MMIO 0x3E4）恢复，与"跳回线程 PC"同一个沿。
> 所以本标签往下这一段是绝对安静的：不会有 tick 插进来把 main 的现场
> 写进 tcb[0]。为什么"自己写 0x00 开中断"不行 —— 见 threads/README.md §4。

### 原第 104–112 行

> 中断向量 0 落到这里（软/硬中断共用；当前只用定时器）
> 进入时：sp = 被中断线程的 sp，r1..r15 = 它的现场，r0 = 0
>
> ⚠ 中断**只在指令边界**被受理（cpu_2bus_ver.v:115 的 `mc_mpc == 0`），
> 而且 isr_running 在整个 ISR 期间为 1（屏蔽嵌套）—— 所以这一整段
> 加上下面那个 C 函数是**不可打断**的，TCB 的读改写天然原子。
> 副作用是调度器本身不可抢占，这正是我们要的。

### 原第 115–118 行

> 1) 现场落盘到**本线程自己的栈上**
> 为什么不用一个固定寄存器存 TCB 指针：r3(gp) 被 qbe 后端当暂存用
> （myrisc32/emit.c:230-235 / :295-320），留不住。只有"先用自己的栈"
> 这一条路 —— 落盘之后寄存器才全部自由。

### 原第 136–140 行

> 2) 交给 C：填 pc、清中断源、选下一个线程
> 参数 a0 = 刚存好的 framep；返回值 a0 = 下一个线程的 framep。
> ⚠ sched_switch 必须是**非 static** 的 C 函数 —— 这样后端才会给它发 .globl，
> 这一句 `call`（= `jal r1, r0, @sched_switch`）才能跨 .o 解析到它
> （myrisc32/emit.c 的 myrisc32_emitfn）。

### 原第 145–148 行

> restore_tail —— 整组装回并 iret。sched_entry 顺着落下来，sched_start 跳过来。
> 进入时：sp = framep

## `threads/mmio.h`

### 原第 1–17 行

> threads/mmio.h —— 【转发头】寄存器表已经按设备拆开了，这里只为**已有代码**保留
>
> 新代码请直接包含你用到的那一份，别从这个壳里拿：
> devices/mem_map.h           内存图 + 各设备基址（唯一一份地址真相）
> devices/gpio.h              GPIO（RTL: devices/gpio_reg.v）
> devices/timers/timers.h     定时器（RTL: devices/timers/hsbus_timer.v）
> devices/intr_ctrl.h         中断控制器 + 中断号（RTL: rtl-design/intr_ctrl.v）
> devices/std-uart/uart.h     用户串口
>
> 为什么留这个壳：threads/ 下已有的 blink2.c / repro.c / repro_sim.c 都写的
> `#include "mmio.h"`（靠 threads/build.sh 的 `-I threads`），一次全改没必要，
> 而且手写的 threads/handwr/ 也可能正引用着它。
>
> 从 threads/ 这个位置能直接写 `../devices/...` —— 引号包含先按**包含者所在
> 目录**查找，所以这个壳不依赖任何 -I 参数。

## `threads/repro.c`

### 原第 1–46 行

> threads/repro.c —— 「循环不随 n 变慢」的最小复现（上板版）
>
> 现象（要复现的）
> 板上跑 blink2.hex 时，busy_wait(N) 的**实际耗时与 N 无关**：
> N =   50000 -> LED0 周期 ≈ 20 个时间片
> N =  500000 -> 还是 ≈ 20
> N = 4000000 -> 还是 ≈ 20~40
> 同一现象在更早的 g_tick 版 delay_ticks() 上也出现过。
>
> 这个程序一次回答三个问题
> 1) 中断关着时这条循环有多快？       —— 见 README 的「怎么量基准」
> 本程序**不量**它：唯一能关中断的开关是 INTR_GLOBAL_EN，而它是**全局**的、
> 不跟着线程走。在关着的那几拍里被定时器抢占，切过去的线程就带着"关中断"
> 的状态醒过来，而且永远等不到下一个 tick —— 整个系统静默死掉。
> （这一版的第一稿就是这么写的，仿真里当场死住，见 README。）
> 所以基准改用 **isr_trivial**：中断照常进，但 ISR 什么都不做、不换线程，
> 被中断的循环拿到完整的 CPU。它跑出来的拍数就是这条循环的真速度。
>
> 2) 循环到底跑完没有？               —— count_loop() 把**真实圈数**报回来
> 这是本复现的核心判据：done != n 就是"被中断打断了"的铁证，
> 不再靠"耗时对不对"去猜。
>
> 3) 是寄存器丢还是内存丢？            —— reg_probe（r4..r15 摊魔数）、
> mem_probe（计数器放内存里）
>
> 量时间的两个尺子
> 1) g_tick —— 定时器 ch0 的时间片。本程序把 TICK_CYCLES 压到 2700（100µs）
> 而不是 1ms：中断来得越密越容易踩到问题，也不必在板上等十几秒才出一行。
> 2) TIMER1_COUNT —— ch1 当**自由计数器**（LOAD=0xFFFFFFFF、周期、不开 IE
> 所以不产生中断）。27MHz 下一拍一个数，elapsed = COUNT_before - after。
>
> 读法
> * D（isr_trivial）的 done 应该 == n，cyc 就是这条循环的真速度。
> * A/B/C1/C2（调度器 ISR）的 done 也应该 == n，cyc ≈ 2×D（另一半时间片
> 分给了 task1）。
> * **谁先 done != n，谁就是出问题的那个。**
>
> 上板：
> bash threads/build.sh NAME=repro ASM="threads/kernel.s threads/repro_probe.s"
> python3 threads/uartrun.py threads/build/repro.hex 20

### 原第 94–106 行

> 中断返回地址的记录环
>
> 为什么要有它：`busy_wait` / `mem_probe` 会提前出来，而 `count_loop` /
> `reg_probe` 不会。两者唯一的差别在**循环收尾那一条分支**上 —— 所以最可疑
> 的就是「中断落在分支上时 iret_addr 记错了地方」（cpu_2bus_ver.v:125-129
> 专门警告过这个失败模式，run_iret_branch.sh 守它）。
>
> 这里把 ISR 每次**读到的** iret_addr 原样存下来。跑完一段循环再看这串 PC：
> * 全落在循环体里          -> iret_addr 没问题，得往别处查
> * 出现循环体外的地址      -> 就是它，回跳被打断到外面去了
> ISR 期间 isr_running=1 屏蔽嵌套，所以这个环不需要额外保护。

### 原第 161–168 行

> 同一形状的循环，但把**真实跑了多少圈**报回来
>
> ⚠ 它是 busy_wait 加了一个计数器，不是逐字同一段代码 —— 但那正是我们要的：
> 多出来的这一条 `done = done + 1` 让"提前出来"从"看耗时猜"变成**直接读数**。
> while (k--) 的语义：k = n..1 各跑一次，k == 0 时退出且 k 变成 0xFFFFFFFF，
> 所以正常 done == n。

### 原第 195–202 行

> D：中断开着，但 ISR 换成"什么都不做的 isr_trivial"（只清中断源、不换线程）
>
> 这是"这条循环本身有多快"的基准：中断照样进，但被中断的循环拿到完整 CPU。
> isr_trivial 不 +g_tick，所以这条看不了 tick，看自己的中断次数 nop 即可
> （nop 的存放地址是 0x2000 那个裸字 —— 中断进来时没有参数，汇编侧只能认死
> 地址；.data 到 0x11xx 为止、任务栈从 0x2800 才起，中间是空的）。

## `threads/repro_probe.s`

### 原第 1–41 行

> threads/repro_probe.s —— repro.c 用的三个汇编原语
>
> 为什么不写成 C
> 这三个函数的**全部意义**就在于精确控制"哪个值放在哪个寄存器里"：
> * reg_probe  要把 12 个不同魔数摊在 r4..r15 上，再原样抄回来 ——
> C 没有"指定寄存器"的语法，写出来编译器会把它们全放栈上，那就变成
> 测内存不是测寄存器了。
> * mem_probe  反过来：计数器**必须**在内存里，而且要复刻 C 版
> `volatile unsigned k; while (k--)` 的三条指令（lw / 减一 / sw）。
> * isr_trivial 是"什么都不做的 ISR"：清两个中断源、记一个数就 iret。
> 用它把"中断进出的开销"和"换线程的开销"分开 —— 这是本复现最关键的
> 一次对照。
>
> ⚠ 本仓库的 C ABI 寄存器号（**唯一真相**：tools/assembler/src/abi_regs.h）
> zero=0  ra=1  sp=2  gp=3  tp/t3=4
> a0=5    a1=6  a2=7  a3=8
> s0=9    s1=10 s2=11 s3=12
> t0=13   t1=14 t2=15
> **参数在 a0=r5 / a1=r6，不在 r10/r11** —— 写错的话 `mv r3, r10` 取到的是
> s1（调用者的一个活跃变量），循环圈数就变成随机值；`snap` 指针也会取成
> 垃圾地址，快照全写飞。本文件第一版就是踩了这个坑（现象：C1 行 bad=fff
> 且 12 个值全 0，因为 g_snap 压根没被写过）。
>
> 帧偏移（reg_probe）
> 4(sp)  ra        —— 唯一的返回地址，最后装回
> 12(sp)  r3        —— 计数器（转完应该是 0）
> 16..60  r4..r15   —— 12 个魔数 0x1004..0x100F
> 64(sp)  snap 指针 —— 转完之后用它当基址把 r3..r15 抄出去
> 帧共 80 字节。
>
> ⚠ 抄快照的时候**故意不关中断**：要测的就是"中断回来之后寄存器还在不在"，
> 关掉中断就把要测的东西屏蔽掉了。
> ⚠ ABI：入口把 r1、r3..r15 全存进自己的帧、出口全装回，所以不管 cproc
> 把哪些寄存器当 callee-saved，本函数都是干净的。
>
> 操作数写法：RISC-V 风格（数据在前）——`sw rs2, imm(rs1)`，与 kernel.s 一致。

### 原第 45–48 行

> void reg_probe(unsigned iters, unsigned *snap)
> 转 iters 圈（计数器在 r3，魔数在 r4..r15），然后把 r3..r15 抄进 snap[0..12]。

### 原第 122–127 行

> void mem_probe(unsigned iters, volatile unsigned *cnt)
> 计数器放在**内存**里 —— 这就是 C 版 busy_wait 的形状：
> lw / 减一 / sw / bne
> a1(r6) 必须活过整个循环（它会被中断打断很多次）。

### 原第 144–160 行

> void mem_probe_j(unsigned iters, volatile unsigned *cnt)
> **和 mem_probe 唯一的差别：回边用"条件分支往前出 + 无条件跳转跳回"**，
> 而不是"条件分支直接往回跳"。
>
> 为什么要这一对：板上实测 `busy_wait` / `mem_probe` / `reg_probe` 会提前
> 出来，而 `count_loop`（qbe 恰好也编成"beq 出去 + jal 跳回"的形状）从不提前出来。
> 两者循环体一模一样，差别只在**收尾那条指令**。
> 这一对把变量收到最小：同一条循环、同一个计数器，只换回边指令。
> （源码用伪指令写，编码就是下面这种；形状才是关键，助记符写法只是可读性）
> mem_probe_c : lw / addi / sw / bnez r13, mp_spin
> └ 编码是 `bneq r13, r0, @mp_spin` —— **条件分支直接回边**
> mem_probe_j : lw / addi / sw / beqz r13, mpj_done / j mpj_spin
> └ 编码是 `beq r13, r0` + `jal zero, r0` —— 回边**无条件**
> 如果 c 坏而 j 好，那问题就锁死在「被中断时，已成立的条件分支没能把 PC
> 稳定在新地址上」。

### 原第 179–195 行

> void isr_trivial(void) —— 什么都不做的 ISR：清两个中断源、记一次数就 iret
>
> 它**不换线程**（不碰 tcb / cur / INTR_IRET_ADDR），也不 +g_tick。
> 拿它和 sched_entry 对照：
> * 用 isr_trivial 时循环还是被提前打断 -> 问题在"中断进出"本身
> * 换回 sched_entry 才打断              -> 问题在 kernel.s 的现场存取
>
> "记一次数"是往 0x2000 那个**裸地址**上加一（.data 到 0x1128 为止，任务栈
> 从 0x2800 才起，中间这段是空的）。C 侧用 ISR_NOP_CNT 读它。
> ⚠ 有这个数才能分清"循环真的被提前打断了"和"量出来的是假的"：
> 若 cyc 很小而 nop_cnt ≈ cyc/TICK_CYCLES，那就是真打断了。
>
> 只用 r5/r6/r13/r14，全部存/装回去 —— 否则这个"对照"自己就把被中断的
> 代码弄坏了，测出来的东西没有意义。
> ⚠ 顺序不能反：先撤定时器的电平，再清 intr_ctrl 的粘滞挂起位。

## `threads/repro_sim.c`

### 原第 1–30 行

> threads/repro_sim.c —— 只给 iverilog 用的最小探针（不上板）
>
> 和 repro.c 的关系
> repro.c 是**上板**那版：靠用户串口把结果打出来。
> 这一份不上板，结果直接写 RAM 里的 R[]，由 test-instr/autotest/repro_tb.v
> 读 —— 仿真里串口太慢，而且 tb 看 RAM 更准、还能留下 PC 轨迹。
>
> ⚠ 这里**完全不碰 INTR_GLOBAL_EN**（除了开头开一次）
> 第一版这个文件里有一段"关中断量基准"，结果仿真直接死住：
> `INTR_GLOBAL_EN` 是**全局**的、不跟着线程走 —— 一旦在关着中断的那几拍里
> 被定时器抢占，切过去的那个线程就带着"关中断"的状态醒过来，而且它自己
> 永远等不到下一个 tick 把它换回来。整台机器静默死掉（g_tick 冻住、PC 卡在
> 另一个线程的自旋里）。这不是 CPU 的问题，是**这个测试写法本身不安全**。
> 要基准就别关中断 —— 用"ISR 什么都不做"（isr_trivial）来量，效果一样。
>
> 量什么
> D : isr_trivial（不换线程）跑 count_loop -> 中断本身的纯开销
> A : 调度器 ISR 跑 busy_wait            -> 出事的那一段
> B : 调度器 ISR 跑 count_loop           -> 同上，但能报出**真实跑了多少圈**
> C : reg_probe（12 个魔数摊在 r4..r15）
> E : mem_probe（计数器在内存里）
>
> 预期：D 的 done == NLOOP；A/B/E 的耗时 ≈ 2×D（另一半时间片给了 task1）。
> **只要 done != NLOOP，就是"循环被提前打断了"的铁证** —— 这是本复现的
> 核心判据，不再靠"耗时对不对"去猜。

## `threads/uartrun.py`

### 原第 2–24 行

> threads/uartrun.py —— 把 threads/build/*.hex 下载到板子并读回用户串口
>
> python3 threads/uartrun.py                          # 默认 blink2.hex，读 15 秒
> python3 threads/uartrun.py threads/build/repro.hex 12
>
> 为什么要有这个脚本（而不是直接 dbg_host.py --prog）
> **DM 的 RESET 不复位外设**（tops/dbg/dbg.v:43 文件头写了"0x32 RESET
> flags[0]=1 -> 连从机一起复位"，但实现里 cmd_addr[0] 只被 OP_HALT 用过，
> 没有 slave_rst 这根线）。dbg_host.py 的下载流程是
> HALT -> BURST_W -> 校验 -> RESET，那个 RESET **只复位 CPU**。
> 于是上一个程序留在 intr_ctrl / 定时器里的状态会**原样留给新程序**：
> 实测残留 GLOBAL_EN=1 ISR_EN=1 IRQS=1 TIMER0_CTRL=7 —— 新程序在 main
> 还在用自己的栈时就会立刻吃一个中断，确定性死住（现象：灯全灭、串口无输出）。
>
> 所以下载**之前**必须把这几个寄存器手写清零。本来该由 RTL 干，但改 RTL
> 要重新综合，这里先用软件绕过去。
>
> 两个串口是分开的，互不干扰：
> /dev/ttyUSB1  调试口（DM，dbg_host.py 走这条）
> /dev/ttyUSB2  用户串口 uart1（pin73/74，接外置 USB-TTL）—— 程序打印走这条

### 原第 41–46 行

> 下载**之前**要清掉的外设寄存器（地址, 值）
> 0xFFFFF000 INTR_GLOBAL_EN = 0
> 0xFFFFF004 INTR_ISR_EN    = 0
> 0xFFFFF00C INTR_IRQS      = 0xFF（W1C，写 1 清）
> 0xFFFFEC00 TIMER0_CTRL    = 0
> 0xFFFFEC10 TIMER1_CTRL    = 0

### 原第 65–71 行

> 用户串口是**独占**的：tty 层里多个读者互相抢字节，谁先 read() 谁拿走。
> 所以只要还有别的程序开着 /dev/ttyUSB2（最常见的是手动开的 putty / minicom），
> 本脚本就只能捡到零星残句 —— 现象是"程序明明在跑，串口一行都收不到"。
> 这里把占用者 SIGSTOP 掉（**不是 kill**），跑完立刻 SIGCONT 还回去，
> 对方的窗口和会话原样保留。

