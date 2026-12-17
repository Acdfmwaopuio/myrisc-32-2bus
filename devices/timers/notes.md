# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `devices/timers/hsbus_timer-tb.v`

### 原第 1–42 行

> devices/timers/hsbus_timer-tb.v —— 【组件测试】hsbus_timer 的单元测试
>
> 只例化 hsbus_timer（**单个通道**），不跑 CPU / 微码 / 汇编 / 北桥；
> 直接打它的 req_* 握手口。两个通道共用端口的验证在 hsbus_timer_pair-tb.v。
>
> ── 被测语义（以 hsbus_timer.v 的文件头为准）─────────────────────────────
> +0x00 CTRL [0]EN [1]MODE(0=单次,1=周期) [2]IE [3]SRC(1=外部边沿) [4]EDGE
> +0x04 LOAD   +0x08 COUNT（可读可写）   +0x0C STATUS [0]EXPIRED，W1C
> * EN=1 才"走一步"：定时器模式每 clk 一步，计数器模式每个输入边沿一步
> * 写 CTRL 让 EN 0→1 且 COUNT==0 时自动装载 LOAD
> * 到期（COUNT 归零/重载那个 posedge）：置 EXPIRED、出 1 拍 tick；
> 周期模式重载 LOAD，单次模式停在 0 且 EN 自动清零
> * irq = IE && EXPIRED（电平、粘滞到 W1C）；输入边沿本身**不出** tick
>
> ── 时序约定（本 tb 的全部测量都建立在这两条上）──────────────────────────
> 1) 单周期设备：req_ready 恒 1、req_done = req_valid，写在该 posedge 落地、
> 回读是组合的。所以"一次总线访问"= 从 negedge 驱动到下一个 negedge 撤销。
> 2) tick 是**寄存器输出**，在"COUNT 归零/重载"那个 posedge 拉高、下一拍落。
> 由此：定时器模式下写 CTRL 使能后第 LOAD 拍出 tick；写 COUNT=N 后第 N 拍
> 出 tick。tb 用 negedge 采 tick（此时该拍的非阻塞赋值都已稳定）并记拍号
> cyc，于是"到期发生在第几拍"可以直接相减比较 —— 周期是不是 LOAD 拍，
> 是算出来的，不是靠眼睛看波形。
>
> ── 计数器模式的驱动约定 ─────────────────────────────────────────────────
> cnt_in 由 tb 在 negedge 驱动，一个"边沿"= 低 2 拍 + 高 2 拍（send_rise），
> 边沿间隔 4 拍，远大于同步器需要的 2~3 拍。cnt-basic/cnt-accum/cnt-polarity/
> cnt-gated 用它；cnt-fast-clk2 反过来**故意**每拍翻转（clk/2），用来钉住
> 这个结构的速度极限（见文件头限制 b）。
>
> ── 用法 ──────────────────────────────────────────────────────────────────
> make timer_tb          # 编译 + 跑 + 判 PASS/FAIL，退出码 0/1
> 或手动（不依赖微码/汇编，任何目录都能跑）：
> iverilog -g 2012 -s hsbus_timer_tb -o /tmp/hsbus_timer_tb.vvp \
> devices/timers/hsbus_timer.v devices/timers/hsbus_timer-tb.v
> vvp /tmp/hsbus_timer_tb.vvp +vcd=/tmp/hsbus_timer.vcd
>
> 输出：
> 每条: "  PASS/FAIL  <name>  <说明>"
> 汇总: "TIMER SUMMARY: <pass>/24 PASS, <fail> FAIL"
> 结论: "TIMER RESULT: PASS" / "TIMER RESULT: FAIL (...)"

## `devices/timers/hsbus_timer.v`

### 原第 1–86 行

> devices/timers/hsbus_timer.v —— **单通道** 32 位定时器 / 计数器，MMIO 从设备
>
> 命名：`hsbus_` = handshake bus 设备前缀（与本目录另一个模块
> hsbus_timer_pair 一致）。**故意不叫 `timer`**：一是容易和各种工具里的保留字
> / 库模块撞名（叫起来也歧义），二是 agent/ 下已经有一个未进构建的旧参考实现
> 叫 `hsb_timer`，同名会让人误以为是一回事。
>
> ⚠ 层次关系：本模块是**一个通道**，只占 4 个寄存器偏移（+0x00 .. +0x0C）。
> 两个通道共用一个总线口 = devices/timers/hsbus_timer_pair.v（它把 addr[4] 当
> 通道选择位，再把 addr[4] 清零后**复用本模块**；见那边的注释）。
> 本模块单独挂到北桥的一个设备端口上也完全可以（那就是"只有 1 个定时器"）。
>
> 总线口与 devices/gpio_reg.v 同构：req_valid / req_we(1=写) / req_addr /
> req_wdata → req_rdata / req_ready / req_done。**单周期设备**：req_ready 恒 1，
> req_done = req_valid，读数据组合输出，主机在 done 那拍采样。
>
> 寄存器偏移按 addr[4:2] 精确译码（8 个槽），**只用 0..3**，4..7 读 0 / 写忽略
> —— 严格译码，不做"只看 addr[2]"那种松译码，否则 0x0C 会别名到 ODR 类的坑
> （gpio_reg.v 的注释里记着同一个教训）。
>
> ── 寄存器映射（偏移 / 位）────────────────────────────────────────────────
> +0x00 CTRL   [0] EN     1 = 计数中；0 = 暂停（COUNT 保持不动）
> [1] MODE   0 = 单次(one-shot)；1 = 周期(periodic)
> [2] IE     1 = 允许中断输出到 irq
> [3] SRC    0 = 内部时钟，每 clk 减 1（**定时器**）
> 1 = 外部 cnt_in 的边沿，每来一个边沿减 1（**计数器**）
> [4] EDGE   计数器模式的边沿极性：0 = 上升沿，1 = 下降沿
> 定时器模式（SRC=0）下这一位无意义
> [31:5] 保留：读 0，写忽略
> +0x04 LOAD   重载值。周期模式 = 周期；启动时被装载进 COUNT
> +0x08 COUNT  当前计数值。**可读可写**：写 = 直接设定剩余时间/当前计数
> +0x0C STATUS [0] EXPIRED 到期标志，**写 1 清除**（W1C）；[31:1] 读 0
>
> ── 计数语义（本文件是唯一定义处，timer-tb.v 按此写）─────────────────────
> 1) 只有 CTRL.EN = 1 时才"走一步"：定时器模式每 clk 一步，计数器模式每个
> 输入边沿一步。EN = 0 就是暂停。
> 2) 写 CTRL 让 EN 由 0→1，且此刻 COUNT == 0（空闲 / 上次已到期）时，
> **自动把 LOAD 装载进 COUNT** —— 于是"启动"只需写 EN=1 一个动作。
> COUNT != 0 时再写 EN=1 是**续跑**（不重装），这就是暂停/恢复。
> 3) 减到 0 的那一步（COUNT 归零 / 被重载的那个 posedge）：
> * STATUS.EXPIRED <= 1（粘滞，直到写 1 清）
> * tick 输出一个 clk 宽的脉冲（寄存器输出，不是组合脉冲）
> * 周期模式：COUNT <= LOAD，继续跑；单次模式：COUNT 停在 0，EN 自动清零
> LOAD = 0 在周期模式下的含义是"每步到期"，不是停摆。
> ⚠ 计数器模式下 tick 仍然**只在计数到 0 时**出，输入边沿本身不出 tick
> —— 否则 tick 频率 = 输入频率，谁拿它当中断源谁被打断死。
> 4) 写 COUNT 的那一拍不减（写优先）；"到期置标志"与"写 STATUS 清标志"撞在
> 同一拍时**到期优先** —— 宁可让中断多来一次，也不吞掉一次到期事件。
> 写 LOAD 时若恰好赶上本拍到期的重载，重载用的是 **LOAD 的旧值**（同一
> always 块里非阻塞赋值的读取语义），所以改周期请在 EN=0 时改。
> 5) irq = IE && EXPIRED，**电平**、粘滞 —— 清标志后才会落，可直接接
> intr_ctrl 的 irq_lines（电平触发那一路）。
>
> ── 计数器模式（CTRL.SRC=1）的三个必须知道的限制 ─────────────────────────
> a) cnt_in 是**异步输入**，先过两级同步器再判沿（下面 3 个 FF）。这 3 个 FF
> 不能省：亚稳态直接进 32 位比较器是会出鬼的。
> b) 于是输入频率有上限：高低电平各要能被 clk 采到至少 2 拍才稳妥
> （≈ clk/4；本结构实测能到 clk/2，但那是拿时序余量换的）。27 MHz 下
> 取 clk/4 ≈ **6.75 MHz**。数干簧管/按键/流量计（Hz~kHz）远远够用；
> 要测几十 MHz 就得用专用输入寄存器，不是这个结构的活。
> c) 机械触点的抖动会 **1:1 变成计数**，硬件不做滤波（做滤波就是参数化的
> 稳定窗口计数器，语义会变复杂）。先用软件去抖：反正有 tick 时基。
>
> 典型用法：
> * 数 N 个脉冲后中断：LOAD=N、MODE=0(单次)、SRC=1、IE=1、写 EN=1
> * 每 N 个脉冲中断一次：同上但 MODE=1(周期)
> * 累计计数不中断：  LOAD=0xFFFF_FFFF、MODE=0、IE=0、EN=1，
> 读 COUNT，总数 = 0xFFFF_FFFF - COUNT（可随时写 COUNT 清零）
>
> ── 为什么用「自减 + 粘滞标志」而不是「自增 + 比较」──────────────────────
> 自减只要一个 32 位减法器加判零，不需要比较寄存器，也不存在"目标值在计数
> 中途被改写后比较语义暧昧"的问题；到期事件天然落在一个确定的拍上。
> 代价是计数器语义下软件要读"剩余量"而不是"已计数量"（见上面的用法）；
> 真需要直接读正数就得再加一个 32 位加法器，那是另一个取舍。
> （agent/hsb_timer.v 是自增+比较的旧参考实现，另有复位 task 里对 reg 做
> 非阻塞赋值的写法问题，未进构建，不要照抄。）
>
> ── 当前状态 / 接进 SoC 还差什么 ─────────────────────────────────────────
> 本目录只做设备本身，**还没接进 soc_v2.v**，CPU 现在访问不到它。
> 要挂上去：用 hsbus_timer_pair.v（两个通道一个端口）或本模块（单通道），
> 在 north_bridge_v2.v 里加一个设备端口（那里警告过要同时改四处：端口列表、
> N_DEV、own_eff、两处拼接）并给一个 MMIO 槽号（建议 0xFFFF_D000，
> addr[14:10]=20；28..31 已被 intr/usart/gpio/dma+ctl 占了），然后在
> soc_v2.v 里照 gpio_dev 例化；irq/tick、cnt_in 各自接到引脚和 intr_ctrl。

### 原第 158–161 行

> 走一步的使能：定时器 = 每拍，计数器 = 每个输入边沿
> 整个设备只有这一处区分两种模式，后面全部共用。

### 原第 170–174 行

> 时序：总线写 + 计数核心
> 顺序要紧：先算计数，再让总线写覆盖 —— 于是"写 COUNT"天然写优先
> （见文件头语义 4）。反之若把计数放后面，写进去的值会被当拍减掉 1。

### 原第 215–226 行

> 回读 mux（组合；主机在 done 那拍采样）
> ⚠ 这里**故意用 assign + 三目**，不用 `always @(*) case`：声明处的初值
> （上面 ctrl=0 那几行）是**不给 always @(*) 发变更通知**的，而复位又只
> 把它写成同样的 0 —— 于是若本模块第一个事务就是读 CTRL，且 req_addr
> 一直没变过，`always @(*)` 自 time 0 之后再没被触发过，req_rdata 会
> 停在 x（实测 iverilog 如此；把 req_addr 换成别的槽再换回来就好了，
> 所以是个"偶发 x"）。连续赋值没有这个问题。改回 always @(*) 前请先
> 想清楚这一点 —— devices/gpio_reg.v 的读 mux 正是 always @(*) 写法。
> ⚠ 读 COUNT 拿到的是**当前活值**：计数中每拍都在变，组合输出在进位
> 那拍可能有毛刺。CPU 在 done 拍采一次是稳的；不要拿它当同步信号。

## `devices/timers/hsbus_timer_pair-tb.v`

### 原第 1–27 行

> devices/timers/hsbus_timer_pair-tb.v —— 【组件测试】hsbus_timer_pair 的单元测试
>
> 验证"**两个通道共用一个握手总线端口**"这件事本身，以及两个通道之间的隔离：
> * 地址映射：+0x00..+0x0C 通道 0 / +0x10..+0x1C 通道 1 / +0x20..+0x3C 空槽
> * 通道间隔离：写一个通道不碰另一个；一个通道跑/停/中断不影响另一个
> * 两通道**同时以不同周期**运行（各自 tick 间隔独立）
> * 一个通道做定时器、另一个做计数器**同时**工作（就是频率计的形状）
> * 空槽读 0、写忽略，绝不别名回通道 0
> 单通道本身的语义（24 项）在 hsbus_timer-tb.v 里，这里不重复。
>
> ── 通道的 CTRL 位（与 hsbus_timer.v 一致）──
> [0]EN [1]MODE(0=单次,1=周期) [2]IE [3]SRC(1=外部边沿) [4]EDGE(1=下降沿)
>
> ── 用法 ──────────────────────────────────────────────────────────────────
> make timer_pair_tb     # 编译 + 跑 + 判 PASS/FAIL，退出码 0/1
> 或手动：
> iverilog -g 2012 -s hsbus_timer_pair_tb -o /tmp/hs_pair.vvp \
> devices/timers/hsbus_timer.v devices/timers/hsbus_timer_pair.v \
> devices/timers/hsbus_timer_pair-tb.v
> vvp /tmp/hs_pair.vvp +vcd=/tmp/hsbus_timer_pair.vcd
>
> 输出：
> 每条: "  PASS/FAIL  <name>  <说明>"
> 汇总: "TIMERPAIR SUMMARY: <pass>/12 PASS, <fail> FAIL"
> 结论: "TIMERPAIR RESULT: PASS" / "TIMERPAIR RESULT: FAIL (...)"

## `devices/timers/hsbus_timer_pair.v`

### 原第 1–43 行

> devices/timers/hsbus_timer_pair.v —— **两个 hsbus_timer 通道共用一个握手总线端口**
>
> 命名：`hsbus_` = handshake bus 设备前缀（见 hsbus_timer.v 文件头）。
>
> 为什么不是"两个设备"：本 SoC 里**设备端口是结构性资源**——
> north_bridge_v2.v 的端口列表是写死的 d0_*..d9_*，N_DEV 是 localparam，加一个
> 设备要同时改四处（端口列表 / N_DEV / own_eff / 两处拼接），而且每个端口都带
> 一整套 2:1 MUX 和 own 位。**通道**却几乎是免费的：一个 hsbus_timer 通道 ≈ 70 FF +
> 一个减法器 + 一个比较器。所以"要两个定时器"不该变成"多挂一个设备"，
> 而该变成"一个设备里放两个通道"—— 这就是本文件存在的理由。
>
> ── 地址映射（相对本设备基址，只用 addr[5:2]）────────────────────────────
> +0x00 CTRL0   +0x04 LOAD0   +0x08 COUNT0   +0x0C STATUS0
> +0x10 CTRL1   +0x14 LOAD1   +0x18 COUNT1   +0x1C STATUS1
> +0x20 .. +0x3C 未实现 = **空槽**：读 0、写忽略（不是别名回通道 0）
>
> ⚠ 本设备只看 **addr[5:2]**，addr[6] 及以上一概不管（由北桥的 MMIO 槽号
> 决定）。于是 base+0x40 会别名回 base+0x00 —— 与 gpio_reg.v 只看 addr[4:2]
> （每 0x20 字节一轮回）是同一类取舍。真要在设备内部杜绝别名，就得把高位
> 也译进来，那等于把"这个设备占多大"写死在设备里，改内存图时要改两处。
> 现在的约定是：**槽内偏移由本设备负责，槽外由北桥负责**。
>
> 通道选择位 = addr[4]，寄存器序号 = addr[3:2]（由 hsbus_timer.v 用 addr[4:2] 译码）。
> 软件侧因此是整齐的 `base + ch*0x10 + reg`；多通道扩展也只是把 addr[4] 变
> 成 addr[5:4]（4 通道 = 64 字节窗口），本文件的骨架不用动。
>
> ⚠ 为什么这里要**清掉 addr[4]** 再喂给通道：hsbus_timer.v 是严格译码的
> （addr[4:2] 八选一，4..7 是空槽），而通道 1 的寄存器在 0x10..0x1C 上，
> addr[4:2] 会读成 4..7 全部落进空槽。所以本模块把 addr[4] 清零，让两个
> 通道**看到同一套 0x00..0x0C 偏移**，通道选择完全由上面的 valid 门控完成。
> 这不是"翻译地址"，只是把通道选择位从地址里摘掉 —— 通道内部依然严格译码。
>
> ── 两个通道的关系 ───────────────────────────────────────────────────────
> 完全独立：各自的 CTRL/LOAD/COUNT/STATUS、各自的 tick/irq，互不影响（除了
> 共用同一个总线口 —— 一拍只能有一笔事务，这本来就是单主机口的语义）。
> 一个通道做定时器、另一个做计数器（CTRL.SRC=1）是最常见的组合：
> "1 个定时通道做闸门 + 1 个计数通道数边沿" 就是频率计/转速表。
>
> ── 顺带一句 ─────────────────────────────────────────────────────────────
> 未实现的空槽返回 done=1 / rdata=0（与 north_bridge_v2.v 对未译码地址的处理
> 一致：宁可给一个"错误事务"，也绝不让主机永远等 ready）。

### 原第 73–76 行

> 译码：addr[5:2]（4 位 16 槽）
> addr[5]=1 → 空槽；addr[4]=通道；addr[3:2]=通道内寄存器

### 原第 83–86 行

> 把通道选择位摘掉：两个通道都看到 0x00..0x0C（见文件头注释）
> ⚠ 两个通道自己的 req_ready/req_done **故意不接**：本层统一生成（所有通道
> 都是单周期的，接上来也只是把同一根线并联）。verilator 会报
> PINCONNECTEMPTY，那是这里的预期行为，不是漏接。

## `devices/timers/timers.h`

### 原第 1–6 行

> devices/timers/timers.h —— 定时器/计数器寄存器表
>
> 地址出处：设备基址见 devices/mem_map.h（TIMER_BASE），寄存器映射与 CTRL 位
> 抄自 RTL devices/timers/hsbus_timer.v 文件头「寄存器映射」。

### 原第 12–15 行

> 寄存器（@ 0xFFFF_EC00）—— 两个通道共用一个总线口
> 通道 0：+0x00..+0x0C     通道 1：+0x10..+0x1C     +0x20 以上是空槽

### 原第 33–36 行

> ⚠ 定时器的 `irq = IE && EXPIRED`（hsbus_timer.v:168）是**电平且粘滞**的。
> ISR 里必须写 `TIMER0_STATUS = TIMER_STATUS_EXPIRED;` 把电平撤掉 ——
> 只清 intr_ctrl 的挂起位是不够的，下一拍电平还在、会被重新置起来。
> 两处都清才是完整的一步（参考实现：test-instr/autotest/timer_cpu.asm:124,127）。

### 原第 38–41 行

> 27MHz 时钟下 1 毫秒的 LOAD 值（= 27e6 / 1000）。
> ⚠ **别**写成带乘法的宏（`MS_TO_LOAD(ms)` 之类）：默认构建里乘除单元可能
> 被裁掉（rtl-design/alu.v:62 的 USE_MULDIV），`ms * 27000` 会编出 `mulu`，
> 仿真里那条指令的语义取决于有没有 -D USE_MULDIV。宁可手算成常量。

