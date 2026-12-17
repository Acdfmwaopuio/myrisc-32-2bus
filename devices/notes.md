# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `devices/gpio.h`

### 原第 1–6 行

> devices/gpio.h —— GPIO 寄存器表
>
> 地址出处：设备基址见 devices/mem_map.h（GPIO_BASE），寄存器分区抄自
> RTL devices/gpio_reg.v 文件头，改 RTL 时必须回来改这里。

### 原第 18–21 行

> 板载 LED0..LED3 镜像 P0 的 ODR[3:0]（tops/dbg/pico_dbg_top.v: `assign led = gpio_odr[3:0]`），
> **低电平点亮** —— ODR 里那一位写 0 = 亮，写 1 = 灭。
> ⚠ P0 的 ODR[7:4] 是 LCD_DEN + MAX98357A 的 I2S 三根线（tops/dbg/dbg.cst），
> 动 LED 时**只能碰低 4 位**，否则会把 I2S/LCD 一起搅了。

## `devices/gpio_reg.v`

### 原第 25–28 行

> ODR 镜像输出：把"这几位现在驱的是什么"引出去给板级复用（本次用途 = LED 指示）。
> ⚠ 给的是 **ODR**（写进去的值），不是引脚电平。准双向"写 1 = 释放"，引脚此时
> 是高阻，若拿引脚去驱动 LED，关灯态会残留一条 3.3V -> 电阻 -> LED -> 引脚的
> 通路，灯会微微亮。ODR 是确定的 0/1，配推挽输出才是驱动 LED 的正确信号源。

### 原第 32–38 行

> IDR 镜像输出：**已经过两级同步的引脚真实电平**，给"要把这根脚当输入用"的
> 片上外设（本次用途 = 定时器的计数输入，见 soc_v2.v 的 cnt_in0/1）。
> 为什么必须用 IDR 而不是 ODR：ODR 是"我要驱什么"，写 1 时引脚是释放的、
> 真正的电平由外部决定 —— 拿 ODR 当输入等于对着自己的输出计数。
> 为什么用**这个**而不是让 soc 直接连引脚：idr 已经同步过了，外设拿到的
> 就是干净的 clk 域信号；而且 idr 是模块内部 reg，引出来比让上层去掏
> 子模块内部信号干净（层次引用在 RTL 里是坏味道）。

### 原第 43–49 行

> 寄存器偏移：按 addr[4:2] 精确译码，其余偏移读 0、写忽略
> （只用 addr[2] 一位的话 0xFFFF_F80C 会别名到 ODR —— 正是"松译码"要防的）
>
> 设备 7（北桥按 addr[14:10] 译码）的窗口是整个 0xFFFF_F800 槽，所以
> P1 的 +0x08/+0x0C **不用动北桥**，只是在同一个从机口里多两个寄存器。

### 原第 57–63 行

> 声明时给初值：复位还没来之前仿真里也是确定值
> ⚠ 复位 ODR = 0 = **全部强驱动拉低**。这是准双向口的固有可能：
> 没有方向寄存器，就没有"上电不驱动"这个状态。P0 那 8 个脚接的
> 都是别人的输入（I2S/LCD/WS2812 的输入脚）或排针，拉低无害；
> P1 接的是 TF 卡槽，复位那几拍会把 CLK/CMD/DAT 强拉低，软件初始化
> 时再释放 —— SD 卡上电要求 CS 保持高 74 个时钟，这里要靠软件
> 尽早把 ODR1 全置 1（见 devices/sd-spi/sd_pins.h 的说明）。

### 原第 105–109 行

> 输出级：准双向 —— 写 0 强拉低，写 1 释放（交给弱上拉/外部）
> 每位一个独立的三态门，所以 8 位互不影响（可以有的一高一低）。
> synth_gowin 会为每一位映射一个 IOBUF，OE = ~odr[i]。

## `devices/intr_ctrl.h`

### 原第 1–7 行

> devices/intr_ctrl.h —— 中断控制器寄存器表 + 中断号
>
> 地址出处：设备基址见 devices/mem_map.h（INTR_BASE），寄存器分区抄自
> RTL rtl-design/intr_ctrl.v 文件头「地址分区」。
> 中断号出处：接线唯一来源 rtl-design/irq_map.v「位号 = 中断号 = 优先级」。

### 原第 13–18 行

> 寄存器（@ 0xFFFF_F000）—— 1KB 窗口
> 0x000 - 0x01F   控制/状态寄存器（8 槽）
> 0x020 - 0x3DF   ISR 向量表 4*N_IRQ（N_IRQ = 16 -> 0x20..0x5F）
> 0x3E0 - 0x3FF   附属寄存器区（贴窗口顶部，加新寄存器不会挤到向量表）

### 原第 27–30 行

> 下一次 iret 之后的中断使能（**只影响 iret**，写它的时候不会立刻开中断）——
> "开中断"和"进线程"因此是同一条 iret 做的事，中间没有能被打断的窗口。
> 复位值是 1（iret = "返回之后中断是开的"），所以线程程序**不需要写它**；
> 要派一个"关着中断跑"的线程才写 0。

### 原第 34–40 行

> ⚠ INTR_SW_TRIG / INTR_ID 是**同一个地址**的写/读两面（intr_ctrl.v 的 0x10 槽），
> 用两个名字是为了让代码自解释；别以为有两个寄存器。
>
> ⚠ 写 INTR_SW_TRIG 是**直接置挂起位**：它绕过 isr_en/global_en，`intr` 立刻变高，
> CPU 在当前指令边界就会进中断。所以**先配好该号的向量表项**再写它，否则
> isr_entry 读回 0、CPU 一跳就到 PC=0（2026-11 板上实测踩过：isr_running 卡在 1，
> 之后所有中断都不再进）。软件触发更适合当"中断路径自检"，不是普通的事件源。

### 原第 45–58 行

> 中断号（位号 = irq_lines 位 = intr_ctrl 的中断号）
> 接线唯一来源：rtl-design/irq_map.v（改号只改那一个文件，然后同步这里）
> 固定优先级：**号小者优先**（8051 风格）。2026-11 起 16 位、**一位一个源**，
> 不再有 "timer 与 exti 或在一起" / "UART 借 exti[4]" 那种线与。
> 号 15 保留：intr_ctrl 无挂起时 0x10 读回 15（IRQ_NONE），别分配出去。
> （16 而不是 32：32 个向量表项的两个 32:1 读 mux 会把 20K 的 LUT4 顶到
> 96%，实测见 rtl-design/irq_map.v 文件头。）
>
> UART 收/发**各占一个号**：RX 排在 TX 前 —— RECEIVE 水位到了不排空会丢字节
> （uart_dev 满时静默丢），TX 水位到了不补只是线上有气泡。
> 两者都是**电平水位**：默认水位 = 收满 / 排空（8051 的 RI / TI 语义）。
> 想用"一次发送完成事件"的语义，把 isr_trig_type 的 bit5 配成 1（上跳沿）。

## `devices/mem_map.h`

### 原第 1–32 行

> devices/mem_map.h —— MyRISC-32 SoC 的内存图与 MMIO 设备基址
>
> 地址从哪里来
> 内存图与设备号：rtl-design/north_bridge_v2.v 文件头「设备端口编号」
> 具体寄存器**不在这里**，在各自设备的头里：
> GPIO    devices/gpio.h                (RTL: devices/gpio_reg.v)
> TIMER   devices/timers/timers.h       (RTL: devices/timers/hsbus_timer.v)
> INTR    devices/intr_ctrl.h           (RTL: rtl-design/intr_ctrl.v)
> UART1   devices/std-uart/uart.h       (RTL: devices/std-uart/uart_dev.v)
> DMA     doc/dma-design.md             (RTL: rtl-design/dma_ctrl.v)
> ⚠ 改内存图/设备号时必须回来改这里 —— 这份表是跟着 north_bridge_v2.v 抄的。
>
> 为什么地址写成 `r0` 相对的**负偏移**而不是 0xFFFF_xxxx
> 1. 硬件上就是这么排的：整个 MMIO 区在 0xFFFF_8000 以上，换算成 32 位有符号
> 数正好落在 [-32768, -1] —— 即**负的 16 位立即数范围内**。
> 2. 汇编器的 `li rd, imm` 展开成**单条** `addi rd, r0, imm`
> （tools/assembler/src/preprocessor.c:152），而 `lw/sw` 的立即数也是 16 位
> （instruction_decoder.v:28，use_rdr_or_rs2=0 时 imm16 取满 16 位）。
> 所以 `*(volatile unsigned *)(-0x800)` 编出来是
> addi t0, r0, -2048
> lw   t1, t0, 0
> 两条。
> 3. ⚠ 但要说实话：写 `0xFFFFF800u` **编出来一模一样**。因为后端的 loadcon()
> 先把常量截成 int32_t（myrisc32/emit.c:202 `n = (int32_t)n;`），
> 于是 0xFFFFF800 也被判成"16 位内"、照样发一条 `li`。
> 负偏移在这里是**风格**（与 devices/*/ 下既有的 uart.h / soft_i2c.h 一致，
> 而且让"这个地址一条 addi 就够"这件事看得见），不是性能差异。
> **不要**为了它去改已经写好的代码。

### 原第 36–52 行

> 1. 内存图
> 0x0000_0000 - 0x0000_3FFF   block0   16K   ❌ 恒 CPU（bootcode + 全局量 + 栈）
> 0x0000_4000 - 0x0000_5FFF   data1     8K   own[1]
> 0x0000_6000 - 0x0000_7FFF   data2     8K   own[2]
> 0x0000_8000 - 0x0000_9FFF   data3     8K   own[3]   ⚠ 超出 r0 直连区
> 0x0000_A000 - 0x0000_BFFF   data4     8K   own[4]   ⚠ 超出 r0 直连区
> 0x0000_C000 - 0xFFFF_7FFF   **未译码空洞**
> 0xFFFF_8000 - 0xFFFF_FFFF   MMIO      32K
>
> ⚠ data1-4 在 2026-10-17 由 4K 加深到 8K（BSRAM 块数不变：4K 深度时每个字节
> 写组只占半块）。地址见 doc/dma-design.md §3.1。
> ⚠ data3/data4 在 0x8000 以上，`lw/sw off(r0)` 够不到，必须用基址寄存器。
> ⚠ 空洞是"**静默成功**"的：北桥对未译码地址返回 done=ready=1 / rdata=0。
> 往空洞里写不报错、只是全丢；往空洞里当栈用，症状是"能跑，但一用栈就算错"。
> 地址算错时**不会崩**，这才是最坑的地方。

