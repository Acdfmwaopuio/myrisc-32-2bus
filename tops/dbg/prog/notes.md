# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `tops/dbg/prog/blink_2x.s`

### 原第 1–22 行

> blink 变体 —— 频率是 tops/blinky/gpio_blink.s 的 **2 倍**（周期减半）
>
> 与 gpio_blink.s 的唯一差别是两处延时立即数：lui r2, 0x10（原来是 0x20）。
> 汇编器里 lui 装进去的是 (X/16)<<16：
> 0x20 -> r2 = 0x0002_0000 = 131072 趟
> 0x10 -> r2 = 0x0001_0000 =  65536 趟   ← 正好一半，所以延时减半
> 整份镜像 44 字节，逐字节只差 2 个字节（偏移 10 和 30 的立即数 02->01）。
>
> 这份程序是用来演示"换程序不重综合"的：主机把它流式下载进 RAM，
> 再 RESET，CPU 就从 PC=0 开始跑这一份。同一个比特流，LED 的节奏变了。
>
> 注意 1：汇编器里 sw 是 `sw <基址rs1>, <数据rs2>, imm`
> 注意 2：延时用内联循环，不调子程序。
> 曾经的理由是"jal 的返回地址写回用了未定义宏" —— **那个 bug 早已
> 修掉**（`make jal-tb` 回归通过）。这里内联只是因为更短。
> 注意"LED 闪烁"这件事本身在新比特流上要打个折：ODR[3:0] 被镜像到
> led[3:0]=pin15..18 且低电平点亮，而本程序只写 ODR 的 bit0，
> 所以是 **LED0 闪、LED1..3 常亮**（详见 tops/blinky/gpio_blink.s）。
>
> 汇编：
> tools/assembler/bin/myrisc32-none-abi-as -i tops/dbg/prog/blink_2x.s \
> -o /tmp/blink_2x.hex -f hex

## `tops/dbg/prog/blink_half.s`

### 原第 1–11 行

> blink_half（jal 版）—— 延时改成用 `jal` 调用的子程序
>
> jal  r1, r0, @dly     调用（r1 = 返回地址）
> jalr zero, r1, 0      返回
>
> 返回地址若是 0，jalr 会跳回 0 从头重启、节奏立刻乱 —— 所以"LED 还能按
> 1/2 频率稳定地闪"本身就说明 jal 的链接与 jalr 的返回都是好的。
>
> 节奏与原来一致：延时计数 0x0004_0000（`lui r3, 0x40`），是 gpio_blink 的 1/2。
> 寄存器：r3=延时计数  r4=写进 GPIO 的值  r1=ra  r2=循环计数
> （GPIO 不再需要基址寄存器：新内存图下 -0x800(r0) 直达 0xFFFF_F800）

## `tops/dbg/prog/blinky_timer.s`

### 原第 1–46 行

> blinky_timer.s -- 用**硬件定时器**当节奏的流水灯：每颗灯 = 正好 TARGET 个 cpu 周期
>
> 下载并运行（**不需要重新综合**，用的是同一个比特流）：
> python3 tops/dbg/dbg_host.py --prog tops/dbg/prog/blinky_timer.s --secs 20
>
> 为什么要另写一支（跟 led_flow.s 的区别）
> led_flow.s 的节奏来自**软件延时环**：每颗灯 = DLY_OUTER × DLY_INNER 次内层
> 循环，而"一次内层循环 = 19.86 拍"是**标定**出来的数 —— 换一条指令、微码动一下，
> 这个数就变，节奏跟着飘（led_flow.s 自己注明"不能按 IPC 粗估，差了 4.4 倍"）。
> 本程序把节奏交给**定时器**（devices/timers/hsbus_timer）：它每拍减 1，
> LOAD0 写多少就正好等多少拍，**与指令耗时无关**，微码再改也不影响节奏 ——
> 这就是"更精确"的全部含义。
>
> 一步（一颗灯）的时序
> ODR 写出去
> -> 写 COUNT0=0 / LOAD0 / 清 STATUS0(W1C)
> -> 写 CTRL0.EN 使能（COUNT==0 会自动装载 LOAD）
> -> 定时器数 **正好 LOAD 拍** -> 置 EXPIRED
> -> 软件轮询 STATUS0 看到 1 -> 下一颗灯
>
> 定时器那一段正好 LOAD 拍（语义见 hsbus_timer.v：使能后第 LOAD 拍出标志）。
> 剩下的"配置 + 轮询 + 收尾"是固定开销 K 拍，**由仿真量出来**（见文件末尾），
> 所以 LOAD 写的是 `TARGET - K`，让**整个一步**正好 TARGET 拍。
>
> 本文件当前 TARGET = 27,000,000 拍 @ 27MHz = **1.000000 秒/颗**，
> 整圈 4 颗 = 4.000000 秒。想换节奏就只改下面 TGT_HI/TGT_LO 两个数。
> 例：0.5 秒/颗 = 13,500,000 = (3295 << 12) + 3392
>
> 寄存器用法（调试器可以**直接读 r6** 看现在亮的是第几颗，不用碰总线）
> r6 = 当前亮灯位 1/2/4/8   r4 = 0xF 掩码   r5 = 输出值
> r7 = 回卷比较值 0x10      r9 = 定时器基址 0xFFFF_EC00
>
> 汇编：
> tools/assembler/bin/myrisc32-none-abi-as -i tops/dbg/prog/blinky_timer.s \
> -o /tmp/blinky_timer.hex -f hex
>
> 硬件路径：CPU `sw` 0xFFFF_F800 -> gpio_dev.odr[3:0] -> pico_dbg_top.v 的
> `assign led = gpio_odr[3:0]` -> dbg.cst 的 led[0..3] = pin 15,16,17,18。
> 板载 LED **低电平点亮**：ODR 某一位写 0、对应那颗亮，所以要"只有第 k 颗亮"
> 就写 0xF 去掉第 k 位（0xE / 0xD / 0xB / 0x7）。
> 只碰 ODR[3:0]：高 4 位引出在 gpio[7:4] = pin 48/51/54/56（LCD_DEN 和
> MAX98357A 的 I2S 三根线），流水灯不该搅它们，所以让它们恒为 0。

### 原第 86–105 行

> K 是怎么来的（别凭感觉改）
> 拿同一支程序、把 TARGET 换成一个小值（比如 10000 = TGT_HI 2 / TGT_LO 1808）、
> K 置 0 跑一遍 `test-instr/autotest/led_flow_tb.v`（它吃 +hex=，吐
> DWELL_CYCLES=每颗灯驻留拍数）：
>
> 量到 dwell = 56 10176 10176 10176 10185 ...   ->   K = 10176 - 10000 = 176
>
> K 就是"COUNT/LOAD/STATUS/CTRL 四条配置指令 + 轮询一圈 + 循环收尾"的固定开销。
> ⚠ 回卷那一颗多 9 拍（多执行一条 `addi r6, r0, 1`），实测 10185：
> 3 颗 = 10000 拍（正好），回卷那颗 = 10009 拍。
> 换算到 1 秒：3 颗 = 1.000000000 s，回卷那颗 = 1.000000333 s（+0.33 µs），
> 整圈 4 颗 = 4.000000333 s。**这 9 拍是 0.08 ppm 量级，比板上 27MHz 晶振
> 自己的误差（几十 ppm）小两三个数量级**，所以不特地为它加补偿代码。
> ⚠ K 本身的不确定度 ≤ **一个轮询周期**（lw+beq 两条 ≈ 20 拍 ≈ 0.74 µs）：
> 到期发生在哪一拍是确定的，但轮询是个 2 条指令的小循环，相位最多差一圈。
> 相对 27,000,000 拍是 0.00007%。要彻底消掉就得改用中断（irq0 已接上），
> 那时误差由 ISR 的固定开销决定，同样是个可标定的常数。

## `tops/dbg/prog/breath_dma.c`

### 原第 1–67 行

> breath_dma.c -- DMA 呼吸灯（自带自检结果块）
>
> C 程序生成波形数组，DMA 把它一位一位挪到 GPIO，LED0 一呼一吸。
> 它**同时把自己干过的事记在 RAM 里**（0x0F00 起的结果块），主机
> （tops/dbg/breath_check.py）下载完跑几秒、HALT、把结果块读回来断言，
> 于是"板上自检"几秒就能出结论 —— 不需要跑几千万拍的整轮仿真。
>
> python3 tops/dbg/breath_check.py                 # 板上自检（推荐）
> python3 tops/dbg/dbg_host.py --prog tops/dbg/prog/breath_dma.c --secs 20
> bash test-instr/autotest/run_breath.sh           # 可选：短版仿真回归
>
> 做的事
> 1. CPU 在 data1（0x4000）里生成一个 **波形数组**，每个字节只用 bit0 ——
> 也就是"一个 PWM 周期的位流"；
> 2. 把 data1 与 gpio 的所有权交给 DMA，启动 **cyclic** 搬运：
> SRC=0x4000 SRC_INC=1（逐字节）DST=0xFFFF_F800（GPIO）DST_INC=0
> width=1 字节，LEN=SLOTS —— 一个周期 SLOTS 个槽，DMA 自己转圈重放；
> 3. CPU 只负责节奏：等这一级亮度"呼吸够久"，收所有权、改占空比、再交出去。
>
> 为什么节奏必须由 CPU 管（不是偷懒，是这套硬件做不到）
> DMA 的速度是**固定**的：一次传输 = 读事务 + 写事务，约 6~7 拍，
> 没有分频、没有限速寄存器。板上 CPU 13.5MHz，约 2M 字节/秒。
> 而 DMA 能看见的 RAM 只有 data1-4 = 16K（block0 恒 CPU，DMA 读不到），
> 所以"一遍搬完"最长只有 16K/2M ≈ **7.3ms**。一个 2 秒的呼吸包络要是
> 全塞进位流需要 4M 字节 —— 差三个数量级。
> => 位流只能负责"高频载波"（SLOTS=256 时 ≈7.8kHz PWM），包络必须由
> CPU 一级一级地喂。这是"没有 DMA 限速"下的必然结论，不是取巧。
>
> 节奏是**硬件计时**，不是软件数圈
> 用 `for(i=0;i<100000;i++);` 拖时间的话，呼吸周期就绑死在编译器的代码
> 生成上了。这里改用 DMA 自己的 `STAT.done` 当节拍器：**cyclic 模式每转完
> 一圈都会置一次 done**，于是 CPU 数"圈数"就等于数"PWM 周期数"。
> 顺带这也是对 cyclic + done-W1C 语义的一次实战检验。
>
> 所有权交接（本程序唯一容易出错的地方）
> data1 与 gpio 两块**必须同时**交给 DMA（own[1] | own[7]）。只交目标的话，
> DMA 第一笔"读 data1"就被北桥拒（PERR），一个字节都写不出去。
> 交接顺序：
> 停 DMA -> 等 busy 落 -> 收 OWN -> 灭灯 -> 重填数组 -> 给 OWN -> 启动
> 不能"一边跑一边改"（DMA 还握着 data1 时 CPU 去写会被判违规、写直接丢掉），
> 所以每级亮度都停一次、改一次、再跑。
>
> 自检判据（VERDICT = 0 表示全过，非 0 = 第一次失败在第几步）
> 1  停机超时（写 CTL=0 之后 busy 迟迟不落）
> 2  等 done 超时（一圈 PWM 迟迟转不完）
> 3  DMA 的 STAT.err 置起（被总线拒绝）
> 4  总线控制寄存器的 PERR.valid 置起（**所有权交接撞车**，本程序最该防的）
> 5  DMA 寄存器回读不一致（SRC/DST/LEN/CTL/SINC/DINC）
> 6  **引脚实证**：让 DMA 只写 1，收权后读 GPIO 的 IDR 必须是 1
> 7  **引脚实证**：让 DMA 只写 0，收权后读 GPIO 的 IDR 必须是 0
> 8  圈数/级数对不上（DMA 少转了或者多转了）
>
> 第 6/7 条是整套自检里最有价值的：它走的是**真实的** DMA -> 北桥 -> GPIO
> 引脚 -> 回读 IDR 这条完整闭环，证明"数组里的 bit0 真的到了引脚上"，
> 而且两个电平都验了 —— 不只是"看起来在动"。
>
> 失败时看得见
> 一旦某步失败：结果块写下 VERDICT 和出问题的亮度级，然后 LED 变成
> **快速闪烁**（和呼吸完全不一样），程序停在那里等主机读数。

### 原第 89–92 行

> 波形数组：data1 的头部。**故意用 unsigned char**（一个字节一个槽），
> 这样 DMA 可以用 width=1、SRC_INC=1 把它当位流搬走。
> ⚠ 别用 int 数组再取低字节：那得 width=1 + SRC_INC=4，"每个字节只使用 bit0"
> 就变成"每个字只使用 bit0"，位流密度差 4 倍。

### 原第 117–120 行

> 一个 PWM 周期的槽数（= 位流字节数，=> DMA 的 LEN）与每级亮度的步进。
> 默认 256 / 4 = 63 级亮度（4..252 槽），载波 ≈7.8kHz。
> 仿真里可以用 -DSLOTS=n -DDUTY_STEP=m 缩一份短版（run_breath.sh 就这么干），
> 判据全是相对量，缩了照样成立。

### 原第 152–155 行

> 结果块刷新：每级亮度写一遍。这样主机**任何时候** HALT 都能读到接近实时
> 的证据（包括"跑到第几级了"），而不是只能在程序正常结束时才拿到。

### 原第 198–204 行

> 生成波形数组：前 duty 个槽是 1，其余是 0
>
> 这是"生成波形数组"那一步，也是本程序唯一动 data1 的地方 —— 调用前必须先
> 把所有权收回来（见 dma_stop）。
> 用 unsigned char 下标（步长 1）：默认构建里乘除单元是裁掉的，不能用乘法。

### 原第 213–223 行

> 停 DMA 并把所有权收回 CPU
>
> 顺序不能换：
> 1. CTL.en=0 -> 中止 cyclic（下一拍状态机回 IDLE，主机口同时撤 valid）；
> 2. 等 busy 落 —— 保证 DMA 之后不会再发起任何事务；
> 3. 再把 OWN 收回。**busy 还没落就收 OWN 是危险的**：DMA 手上那笔事务
> 会突然被换主，data1 的窗口适配器正好停在 S_DONE 等 valid 撤下，而
> CPU 立刻又抬起了新事务的 valid —— 适配器就卡住了。
> （只要 OWN 的收回晚于 busy 落下，就永远撞不上这个窗口。）

### 原第 238–245 行

> 配置 + 启动
>
> SRC_INC = 1   逐字节取（位流密度最高）
> DST_INC = 0   GPIO 地址不动 —— "打固定外设"的用法
> width   = 0   每次 1 字节（CTL[4:3]=0）
> cyclic  = 1   转完一圈自动重装、接着来（0 = 一次性，跑完自己停）

### 原第 257–266 行

> 保持当前亮度 passes 个 PWM 周期
>
> 节拍来自 DMA：cyclic 每结束一圈置一次 STAT.done，CPU 数圈即可。
> **先清后等**：看到 done 一定属于这一圈，不会把上一圈遗留的当成这一圈。
> （清与等之间跨过圈边界的话最多多等一圈：SLOTS=256 时约 128µs，
> 相对一级 16ms 是 0.8%，对 LED 无所谓。）
> 顺手数轮询圈数：一圈的轮询圈数应该和 SLOTS 同量级 —— 这是"DMA 真的搬了
> 一整圈、不是立刻返回"的旁证。

### 原第 303–307 行

> 【引脚实证】让 DMA 跑完一整圈（一次性，非 cyclic），最后写进 GPIO 的
> 一定是 PAT[SLOTS-1] = val。收权后读 GPIO 的 IDR —— 那是**真实的引脚电平**。
> 返回读到的位；超时/被拒返回 0xFFFFFFFF。

## `tops/dbg/prog/dbg_con_out_test.c`

### 原第 3–15 行

> 手动编译教程,不要改
> 0 来到项目根目录
> #1 IR生成
> ./tools/cproc-qbe-cc/cproc/cproc tops/dbg/prog/dbg_con_out_test.c -o /tmp/main.ssa -emit-qbe -I devices -I stdlib
> #2 汇编代码生成：
> ./tools/cproc-qbe-cc/qbe-1.2/qbe /tmp/main.ssa -o /tmp/main.asm
> #3 编译汇编代码.
> ./tools/assembler/bin/myrisc32-none-abi-as tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s /tmp/main.asm devices/dbg-con/dbg_con.s -o /tmp/main.hex -f hex
> #4 debugger, 上机
> python3 tops/dbg/myrisc32-none-abi-dbg.py
> l /tmp/main.hex; rs

## `tops/dbg/prog/dbg_con_test.s`

### 原第 1–17 行

> dbg_con_test.s —— 调试控制台（P3.5）的最小组件测试程序
>
> 用途：`make dbg-sim`（tbs/dbg-tb.v）把它流式下载进 RAM、RESET 之后，用
> 0x04 CON 命令把字符收回来，逐字节比对 "Hi\n"。
>
> 它故意**链接真正的 devices/dbg-con/dbg_con.s**（不是自己内联一份），
> 这样仿真同时验两件事：
> 1. RTL 那条路：CPU 执行 csrrw 写 CSR 15 → DM 捞字符 → 主机能读到；
> 2. 程序侧那 36 字节（9 条指令）的汇编原语（CSR 轮询 + 有界超时 + 写）真的能用。
>
> 汇编（由 Makefile 的 dbg_con_hex 规则做，注意**程序在前、helper 在后**：
> 复位向量硬连线到 0，入口必须是镜像的第一个字）：
> tools/assembler/bin/myrisc32-none-abi-as \
> -i tops/dbg/prog/dbg_con_test.s -i devices/dbg-con/dbg_con.s \
> -o /tmp/dbg_con_prog.hex -f hex

## `tops/dbg/prog/dma_uart_tx.s`

### 原第 1–35 行

> dma_uart_tx.s -- DMA **直接**把字节灌进 uart_dev 的 TX（DMA -> UART 发送）测试
>
> python3 tops/dbg/dma_uart_check.py        # 主机侧：下程序、设参数、跑三种情形
>
> 为什么要有这个测试
> DMA 是通用总线主机，"能不能搬串口"是**所有权**问题，"搬得对不对"是**节拍**
> 问题（doc/dma-design.md §7.9）。DMA 目前**没有 DREQ / pace 输入**，所以它只会
> 全速搬（~6 拍/字）；uart_dev 的 TX FIFO 满时**静默丢弃**写入。于是：
> * 整块 ≤ 2047 字节（FIFO 深度）→ 全部入队、能全发出去；
> * 整块 > 2047 字节 → 超出的部分被静默丢掉（总线不报错、DMA 也收不到 error）。
> 本程序就是把这三种情形量出来（整块小 / 整块大 / 分块+等排空）。
>
> 参数（主机用 BURST_W 写，复位不清 RAM）：
> 0x3F0 = len    传输次数（每次写 1 个字 = uart 发 1 个字节，取低 8 位）
> 0x3F4 = chunk  0 = 一次性整块；>0 = 分块大小（要求 len % chunk == 0）
>
> 结果块 @0x300（10 个字，主机 HALT 后 BURST_R 读回）：
> +0x00 CNT（DMA 完成的传输次数；末笔不自增，期望 len-1）
> +0x04 DMA STAT（bit1 done, bit2 err）
> +0x08 dma_cycles = t0-t1（t1 到"最后一次 DMA 搬完"）
> +0x0C drain_cycles = t1-t2（等到 tx_empty）
> +0x10 total = t0-t2（≈ 真上线的字节数 × 2340 拍/帧）
> +0x14 结束 STAT（bit5 = tx_empty）
> +0x18 marker 0x5A5A
> +0x1C bus_ctrl PERR（有没有 DMA/CPU 违规）
> +0x20 len     +0x24 chunk（回读参数，确认主机写进来了）
>
> 时序：DIV=233（27 MHz -> 115200），一帧 = 10*(233+1) = **2340 拍**，
> 所以"线上真的发出去多少字节" = total / 2340。
>
> ⚠ 分块模式每块之间要把 OWN 还给 CPU 才能读 uart STAT（DMA 拥有 uart 时
> CPU 读 0xFFFF_F400 会被北桥判违规、记 PERR）。

## `tops/dbg/prog/gpio_check.s`

### 原第 1–45 行

> gpio_check.s -- 8 位准双向 GPIO 的**板上自检**（不跑 C、不跑 DMA）
>
> python3 tops/dbg/gpio_check.py
>
> 为什么要写成"程序 + 结果块"而不是让主机直接读寄存器
> DM（tops/dbg/dbg.v）的地址上限是 RAM_LIMIT = 0x8000，**够不到 MMIO**：
> 主机想 SB/LB 一下 0xFFFF_F800 会被回 BAD_ADDR。所以还是老办法：
> 程序自己把 GPIO 折腾一遍、把每次读回的值写进 block0 的结果块，
> 主机 HALT 之后用 LB 把结果块读回去判定。顺带这条路径还顺手验了
> "CPU 用 lw/sw 访问新 GPIO 寄存器"这件事本身。
>
> 测什么（结果块 0x0F00 起，主机逐项判）
> +0x00  ODR 复位值                 期望 0x00
> +0x04  ODR=0xFF 之后读 IDR        期望 0xFF  ← **弱上拉真的生效的直接证据**
> +0x08  ODR=0x00 之后读 IDR        期望 0x00  ← 强驱动拉低
> +0x0C  ODR=0xA5 之后读 IDR        期望 0xA5  ← 写 1 靠上拉、写 0 强低，逐位独立
> +0x10  ODR 回读                   期望 0xA5  ← "ODR 读的是我写的"
> +0x14  ODR=0x55 之后读 IDR        期望 0x55
> +0x18  ODR=0xAA 之后读 IDR        期望 0xAA
> +0x1C  读未实现偏移 +0x08         期望 0x00  ← 精确译码，不许别名到 ODR
> +0x20  写未实现偏移之后的 ODR 回读 期望 0xA5  ← 写未实现偏移不许动 ODR
> +0x24  连写 3 次 0x33 之后的 ODR   期望 0x33  ← 幂等
> +0x28  连写 3 次 0x33 之后的 IDR   期望 0x33
> +0x2C  ODR=0xFF 之后读 IDR        期望 0xFF  ← 收尾再验一遍上拉
> +0x30  保留
> +0x34  保留
> +0x38  保留
> +0x3C  完成标志                   期望 0x0000_0001
>
> 跑完之后：**逐位游走**
> 自检完成后程序进入
> ODR = 0x01, 0x02, 0x04, ... 0x80, 再回到 0x01，每档约 0.4 秒
> 也就是"只有一位是释放（弱上拉到高），其余 7 位强拉低"。
> 拿 LED 或万用表按 gpio[0..7] 的引脚顺序点一遍，就能确认**引出顺序**
> 与 .cst 里写的一致（表在 gpio_check.py 的输出里打）。
>
> 寄存器用法：r2=结果块基址  r4/r5=数据  r6/r7=游走  r8/r9=延时
> 引脚映射（见 tops/dbg/dbg.cst）：
> gpio[0]=79  gpio[1]=86  gpio[2]=49  gpio[3]=55
> gpio[4]=48  gpio[5]=51  gpio[6]=54  gpio[7]=56

## `tops/dbg/prog/intr16_board.s`

### 原第 1–47 行

> intr16_board.s -- 板测：16 源中断控制器 + UART 收/发水位中断
>
> python3 tops/dbg/intr16_check.py           # 主机侧：下程序、跑、读结果块
>
> 为什么要用"程序 + 结果块"
> DM 的 RAM_LIMIT = 0x8000，够不到 0xFFFF_Fxxx 的 MMIO。所以只能让程序自己
> 去折腾带 MMIO 的寄存器、把每一步读回的值写进 block0 的结果块 @0x300，
> 主机 HALT 后用 BURST_R 读回来逐项判。
>
> ⚠ 本程序踩过的坑（写在这里，免得下次再踩）
> 软件置挂起（写 0x10）**绕过 isr_en/global_en 直接让 intr 变高**：intr_ctrl
> 的 `intr = irqs != 0`，所以"挂起位 = 1"就一定会在下一个 mpc==0 进中断，
> 跟 global_en 没关系（global_en 只挡"新事件进挂起位"）。
> 第一版就在优先级测试里这么干了：向量表还是 0，CPU 一跳就跳到 PC=0，
> 于是 isr_running 永远卡在 1、后面所有中断都进不来（现象：挂起位 0x20 一直
> 在，但 ISR 一次都没跑）。正确做法是**先把被置位的号的向量表项指到一个
> "探针 ISR"**（0x520），由它记录 INTR_ID、W1C 全部、iret，再继续。
>
> 测什么（对应 2026-11 的中断改造）
> A. intr_ctrl 是 **16 源** 版本：
> * 无挂起时 0x10 读回 15（IRQ_NONE）；
> * 向量表 index 0（0x20）和 index 15（0x5C）都能写回；
> * 越界 index 16（0x60）写被忽略、读回 0，且 0x5C 不受影响。
> B. UART 水位寄存器（+0x18 TXWMK / +0x1C RXWMK）：
> * 复位值都是 2047（= 排空 / 收满）；
> * 写 1535 / 1 能读回；恢复 2047 后 STAT[7:6] 应为 tx_wmk=1、rx_wmk=0。
> C. 固定优先级（真进 ISR，探针记录 INTR_ID）：
> * irq4|irq6 同时挂起 → 探针读到 4（号小者优先）；
> * irq2|irq9 → 读到 2；探针 W1C 后挂起位归零。
> D. 整条链（真中断）：
> TX FIFO 排空（TXWMK 复位 2047）→ irq_tx 上跳沿 → irq_map[5] →
> intr_ctrl 挂 irqs[5] → CPU 进 ISR @0x400 → 写证据 + W1C → iret 返回。
> 程序配的是 isr_trig_type bit5 = 1（上跳沿），把"电平水位"当一次事件用。
>
> 结果块 @0x300（主机逐项判，期望值见 intr16_check.py）
> +0x00 id_none     +0x04 vec0        +0x08 vec15_w     +0x0C oob60_r
> +0x10 vec15_after +0x14 isr_en_rst  +0x18 irqs_clean  +0x1C txwmk_rst
> +0x20 rxwmk_rst   +0x24 txwmk_rw    +0x28 rxwmk_rw    +0x2C stat_wmk
> +0x30 probe_id1   +0x34 probe_cnt   +0x38 probe_id2
> +0x3C txempty_seen +0x40 tx_isr_cnt +0x44 tx_isr_val
> +0x48 irqs_after  +0x4C id_after    +0x50 marker

### 原第 55–58 行

> ── P0 清场 ─────────────────────────────────────────────────────────────
> DM 的 0x32 RESET 只复位 CPU；uart 的 DIV/指针、FIFO 内容和 intr_ctrl 的
> 挂起位都保持上一次运行的样子（FIFO 存储体本身没有复位路径）。所以这里
> 自己清：关中断 → W1C 清挂起 → DIV=1 快速排空 TX → 读空 RX。

### 原第 193–196 行

> ISR @0x400：irq5 = UART TX 水位（本程序按"发送完成事件"用）
> ⚠ 不许碰主程序还要用的寄存器：只用 r1/r11/r13/r14/r15。

### 原第 210–213 行

> 探针 ISR @0x520：记录进入时的 INTR_ID（= 固定优先级的实际结果）、
> W1C 全部挂起位、iret。用于 C 段的优先级测试。

## `tops/dbg/prog/jal_call.s`

### 原第 1–34 行

> jal/call 调用与返回 测试 —— 同时验两件事
>
> (1) 2F-jal 的**返回地址回写**
> 背景：2F-jal 的写回字曾经丢掉整个 abus_sel 字段（微码源里用了不存在的宏
> `abus_sel_dtmp`，预处理器不展开也不报错），于是 `jal rd, ...` 写回的
> 返回地址恒为 0。函数调用因此直接坏掉；但仓库里所有程序都只用
> `jal zero` 当跳转（往 r0 写 0 没有副作用），所以这个 bug 在现有测试里
> 结构上就看不见。源在 6825dc1 修好了，产物却一直没重编。
>
> (2) `call` 伪指令的**跳转目标**
> 背景：`call X` 曾经展开成 `jalr r1, r0, @X`。@X 的重定位是 PC 相对
> （S − P），而 jalr 的语义是 `PC = rs1 + imm`（基址是**寄存器**）——
> 于是 PC = 0 + (X − 本条地址) = X − 本条地址，调用点不在地址 0 就必然
> 跳错。2026-10-02 改成展开 `jal r1, r0, @X`（PC 相对）。
> 本程序用的正是 `call`/`ret` 伪指令，所以它同时钉住了这个 bug：
> 修之前，0x08 处的 `call func`（func 在 0x14）编码成目标 0x14−0x08=0x0C，
> PC 会落到 0x0C —— 那是 `here` 的死循环，于是下面两笔内存**都写不出来**。
>
> 本程序把三件事分别记进 RAM 的观察窗口，让主机（或仿真 tb）读回来判定：
> 0x1000 = r1      期望 0x00000008   call 存下来的返回地址
> 0x1004 = 0x11    期望 0x11         执行流真的回到了调用点的下一条
> 0x1008 = 0x22    期望 0x22         被调函数真的执行了
>
> 返回地址坏掉（r1 = 0）时的现象：函数照样执行（0x1008 = 0x22），但
> `ret` 会跳回 0 从头重启，于是 **0x1004 永远不会被写** —— 这一条是二值判据，
> 不用管时序也能判。
>
> 汇编（仿真与板上共用同一份 .s）：
> tools/assembler/bin/myrisc32-none-abi-as -i tops/dbg/prog/jal_call.s \
> -o /tmp/main.hex -f hex      # 仿真：wide_ram 读 /tmp/main_words.hex
> make jal-tb                      # 一键跑这个回归（见根 Makefile）
> python3 tops/dbg/dbg_host.py --prog tops/dbg/prog/jal_call.s --secs 2
>
> 注意：汇编器里 sw 是 `sw <数据rs2>, imm(<基址rs1>)`（括号里是基址）

## `tops/dbg/prog/led_flow.s`

### 原第 1–43 行

> led_flow.s -- 流水灯：4 颗板载 LED 逐颗点亮、首尾相接循环流动
>
> 下载并运行（**不需要重新综合**，用的是同一个比特流）：
> python3 tops/dbg/dbg_host.py --prog tops/dbg/prog/led_flow.s --secs 20
>
> 硬件路径（为什么是这一条）
> CPU `sw` 到 0xFFFF_F800  ->  gpio_dev.odr[3:0]
> pico_dbg_top.v          :   assign led = gpio_odr[3:0];
> dbg.cst                 :   led[0..3] = pin 15,16,17,18（LED0..LED3）
>
> 板载 LED 是**低电平点亮**，所以 ODR 的某一位写 0、对应的 LED 亮。
> 要"只有第 k 颗亮"，ODR[3:0] 就得是 0xF 去掉第 k 位，即 0xE / 0xD / 0xB / 0x7。
>
> 怎么算出来的
> 用一个 one-hot 的"亮灯位" m（1,2,4,8），输出值直接取它 4 位的反：ODR = 0xF - m。
> 因为 m 是 one-hot 且 ≤ 8，0xF - m 恰好等于 4 位取反，不需要 xor/not：
> m=1 -> 0xE(LED0)  m=2 -> 0xD(LED1)  m=4 -> 0xB(LED2)  m=8 -> 0x7(LED3)
> 每步 m += m（左移一位），溢出到 0x10 就回到 1（首尾相接）。
>
> 本程序只碰 ODR 的低 4 位，高 4 位恒为 0 —— 那 4 位引出在
> gpio[7:4] = pin 48/51/54/56（LCD_DEN 和 MAX98357A 的 I2S 三根线），
> 流水灯不该去搅它们，所以让它们安静地保持低电平。
>
> 延时（数值是**算出来的**，不是试出来的）
> 两级空转循环，DLY_OUTER/DLY_INNER 是唯一的节奏旋钮：改大就慢、改小就快。
> 内层循环 = `addi` + `bneq` 两条，仿真实测 **19.86 拍/次**，即 ≈10 拍/指令 ——
> 微码取指公操作的固定开销很大，所以**不能按 IPC 粗估**（粗估 4.5 拍/次，
> 差了 4.4 倍；照粗估填数，板上会慢成 1 秒/颗）。
> 板上 27MHz 直连时：
> 每颗灯驻留 = DLY_OUTER * DLY_INNER * 19.86 / 27e6 秒
> 14 * 20000 * 19.86 / 27e6 = 5.56e6 拍 = 0.206 秒
> 整圈 4 颗约 0.82 秒。想更快就减 DLY_OUTER（改成 7 即约 0.1 秒/颗）。
>
> 汇编：
> tools/assembler/bin/myrisc32-none-abi-as -i tops/dbg/prog/led_flow.s \
> -o /tmp/led_flow.hex -f hex
>
> 寄存器用法：r2=外层延时  r3=内层延时  r4=掩码0xF  r5=输出值  r6=亮灯位  r7=回卷比较值

## `tops/dbg/prog/led_flow_c.c`

### 原第 1–59 行

> led_flow_c.c -- 流水灯（**C 版**）：4 颗板载 LED 逐颗点亮、首尾相接循环流动
>
> python3 tops/dbg/dbg_host.py --prog tops/dbg/prog/led_flow_c.c --secs 20
>
> 和 led_flow.s 的关系
> 现象与 led_flow.s **完全一样**，只是源码换成 C —— 走的是
> cproc -> qbe -> 汇编器 这条链（和 breath_dma.c 同一条），
> 所以它顺带验证了"C 工具链能编出带循环/延迟的裸机程序"。
> 两支程序用的是**同一个比特流**，不需要重新综合。
>
> 硬件路径（为什么是这一条）
> CPU `sw` 到 0xFFFF_F800  ->  gpio_reg.odr[3:0]
> pico_dbg_top.v          :   assign led = gpio_odr[3:0];
> dbg.cst                 :   led[0..3] = pin 15,16,17,18（LED0..LED3）
>
> 板载 LED 是**低电平点亮**，所以 ODR 的某一位写 0、对应的 LED 就亮。
> 要让"只有第 k 颗亮"，ODR[3:0] 就是 0xF 去掉第 k 位，即 0xE/0xD/0xB/0x7。
> 用一个 one-hot 的"亮灯位" m（1,2,4,8），输出值直接取它 4 位的反：
> ODR = 0xF - m —— m 是 one-hot 且 ≤ 8，0xF - m 恰好等于 4 位取反，
> 不需要 xor/not，也就不需要动 ALU 之外的东西。
> 每步 m += m（左移一位），溢出到 0x10 就回到 1（首尾相接）。
>
> 本程序只碰 ODR 的低 4 位，高 4 位恒为 0 —— 那 4 位引出在
> gpio[7:4] = pin 48/51/54/56（LCD_DEN 和 MAX98357A 的 I2S 三根线），
> 流水灯不该去搅它们，所以让它们安静地保持低电平。
> （gpio_reg 复位后 ODR = 0 = 8 个脚全部强拉低，所以"保持低"就是不复位后的
> 缺省状态，本程序写 0x0E..0x07 也一直把它们摁在低电平。）
>
> 延时（数值是**算出来的**，不是试出来的）
> 两级空转循环，DLY_OUTER / DLY_INNER 是唯一的节奏旋钮：改大就慢、改小就快。
> 内层循环的实测拍数见下面的 DLY_INNER 注释（是按反汇编数出来的，
> 并且对每条指令的取指功操作开销都算过）。**不能按 IPC 粗估** ——
> 微码取指公操作的固定开销很大（约 10 拍/指令），照 IPC 估会差好几倍。
>
> ⚠ 默认构建（alu.v:62）把乘除单元裁掉了，所以这里**不能出现 `*` / `/` / `%`**：
> 本程序全靠 `m + m` 与常数比较，一条乘除都没有。
>
> 汇编 / 上板
> # 只编译（产物是字节级 hex；板上用调试器下载时 dbg_host.py 会自己编）
> tools/cproc-qbe-cc/cproc/cproc -emit-qbe tops/dbg/prog/led_flow_c.c -o /tmp/led.ssa
> tools/cproc-qbe-cc/qbe-1.2/qbe -o /tmp/led.asm /tmp/led.ssa
> # crt0 是**第一个输入**（复位向量硬连线到 0，段基址按命令行顺序分配）
> tools/assembler/bin/myrisc32-none-abi-as \
> -i tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s \
> -i /tmp/led.asm -o /tmp/led.hex -f hex
>
> # 下载并运行（同一个比特流，不用重新综合）
> python3 tops/dbg/dbg_host.py --prog tops/dbg/prog/led_flow_c.c --secs 20 --restore
>
> # 想让它当"上电缺省镜像"（一上电就跑，需要重新综合）
> cd tops/dbg && make build_save=1 \
> prog=../../tools/../tops/dbg/prog/led_flow_c.hex
> （prog 要的是**汇编器产出的 hex**，不是 .c；见文件末尾的说明。）

### 原第 68–85 行

> 每颗灯驻留多久。两级循环，改这两个数就改快慢。
>
> 内层循环的代价是**仿真实测**出来的（test-instr/autotest/run_led_flow.sh）：
> 用 DLY_INNER = 200 / 400 各跑一遍取斜率，把"外层每趟固定开销"和"内层每次
> 迭代"分开，得到
> 内层每迭代 C = 57.00 拍        外层每趟固定开销 A = 182.00 拍
> 于是    每颗灯驻留 = DLY_OUTER * (A + DLY_INNER * C)
> 14 * (182 + 7000 * 57) = 5,588,548 拍
> 板上 27MHz 直连（dbg_reload=233）：
> 每颗灯 ≈ 0.207 秒，整圈 4 颗 ≈ 0.83 秒
> 想更快就减 DLY_OUTER（改成 7 就约 0.104 秒/颗）。改完这两个数不用重跑仿真，
> 按上面的式子重算即可；要重新标定就跑一次 run_led_flow.sh。
>
> ⚠ 这里的 57 拍/迭代 = **约 9.5 拍/指令**（内层循环展开成 6 条指令）。
> 微码取指公操作的固定开销很大，所以**绝不能按 IPC 粗估** ——
> led_flow.s 头部记过这个坑：按 IPC 估会差 4.4 倍，照估的数填进去板上会慢成 1 秒/颗。
>
> 用 #ifndef 包着，仿真时可以 -D 缩一份短的（和 breath_dma.c 的 HOLD/SLOTS 一个套路）。

### 原第 115–118 行

> 空转。为了让这层循环不被优化掉、也为了让
> 拍数**可数**，这里不放任何访存 —— 全靠编译器
> 把 o/i 放在寄存器里，循环体就是 addi + bneq。
> （qbe 不做死循环消除，实测生成的就是这两条。）

## `tops/dbg/prog/uart_fifo_cap.s`

### 原第 1–37 行

> uart_fifo_cap.s -- 板测：uart_dev 的三个 FIFO 只读寄存器
> +0x0C TXREM / +0x10 RXREM / +0x14 FICAP
>
> python3 tops/dbg/uart_fifo_cap_check.py      # 主机侧：下程序、跑、读结果
>
> 前提
> * 比特流里带 uart_dev（Makefile 的 -D USE_USART），且是**带 TXREM/RXREM/
> FICAP 的新版**（2026-11）；
> * 用户串口 pin73(tx) <-> pin74(rx) **回环接线**：程序发出去的字节会被
> 自己收回来，所以 RXREM 可以被确定性地驱动。
>
> 语义（务必记牢）
> 三个寄存器都是只读。TXREM/RXREM 是"**还能再装几个**"，不是"已经用了多少"：
> 空 FIFO = 2047、满 FIFO = 0、已用 = 2047 - REM
> 2047 而不是 2048：11 位指针 + 2048 深存储，满判据浪费 1 格。
>
> 结果的"确定值"是怎么来的
> 一帧 = 10*(DIV+1) 拍。DIV=233 -> 2340 拍；DIV=1000 -> 10010 拍。
> * T5 写 8 个字节：写循环只要 ~100 拍，远小于一帧，期间**只有第 1 个字节**
> 被弹进移位寄存器（tx_start 一起帧就弹），所以 FIFO 里恰好 7 个 ->
> TXREM = 2047-7 = **2040**。
> * T2 发 2111 字节（> 2047）并等 tx_empty：RX FIFO 一定被灌满（多出来的
> 静默丢弃）-> RXREM = **0**。之后读空 2047 个 -> 回 **2047**。
> * T8 在 DIV=1000 下灌满 TX -> TXREM = **0**（一帧 10010 拍，读寄存器
> 的那几拍里不会有字节排走）。
>
> 结果块 @0x300（13 个字 + marker，主机 HALT 后 BURST_R 读回）：
> +0x00 FICAP        +0x04 TXREM 空闲      +0x08 RXREM 空闲
> +0x0C RXREM RX满   +0x10 TXREM 排空后    +0x14 RXREM 读空后
> +0x18 TXREM 写8个  +0x1C RXREM 收8个     +0x20 RXREM 读8个后
> +0x24 TXREM 再排空 +0x28 TXREM TX满      +0x2C FICAP 再读
> +0x30 marker 0x5A5A  +0x34 灌满时的 STAT  +0x38 清场前的 RXREM（诊断）

### 原第 44–58 行

> P0 清场
> ⚠ 两层要分清（2026-11 板上实测踩过）：
> 1) DM 的 0x32 RESET 只驱动 cpu_rst：soc_v2 里只有 CPU 收
> `rst | dbg_cpu_rst`，uart_dev 收的是 **SoC 上电复位 rst**。所以
> DM RESET 之后 uart 的**指针寄存器**（queue_head/queue_tail）都没动
> —— 上一次运行留下的"未读字节"仍然算数（实测 RXREM 读回 2010）。
> （"复位"在这里只意味着 CPU 从 PC=0 重跑，不意味着外设状态归零。）
> 2) FIFO 的存储体（dualport_mem 的 mem）**本来就没有复位路径** —— 它是
> BSRAM，硬件上复位不了，`initial` 只对仿真有效。就算 SoC 的 rst 拉
> 一次，清的也只是指针，mem 里的旧内容照旧留着；这不影响功能，因为
> 空/满只看指针，空时读 DATA 被 rx_req 门控返回 0（见 fifo_ctrl.v）。
> 所以这里必须自己把状态清干净：
> 1) DIV=1（最快）把遗留 TX 队列排空 —— 只看 tx_empty，不管 RX 收得对不对；
> 2) 再把 RX FIFO 读空，直到 RXREM 回到容量。
> 实测第一次不经清场时 RXREM_idle 读回 2010（= 遗留 37 字节）。

