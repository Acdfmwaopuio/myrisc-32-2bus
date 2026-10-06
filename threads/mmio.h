//=============================================================================
// threads/mmio.h —— MyRISC-32 SoC 的 MMIO 寄存器表（**唯一一份地址真相**）
//
// 为什么地址写成 `r0` 相对的**负偏移**而不是 0xFFFF_xxxx
// ----------------------------------------------------
//   1. 硬件上就是这么排的：整个 MMIO 区在 0xFFFF_8000 以上，换算成 32 位有符号
//      数正好落在 [-32768, -1] —— 即**负的 16 位立即数范围内**。
//   2. 汇编器的 `li rd, imm` 展开成**单条** `addi rd, r0, imm`
//      （tools/assembler/src/preprocessor.c:152），而 `lw/sw` 的立即数也是 16 位
//      （instruction_decoder.v:28，use_rdr_or_rs2=0 时 imm16 取满 16 位）。
//      所以 `*(volatile unsigned *)(-0x800)` 编出来是
//          addi t0, r0, -2048
//          lw   t1, t0, 0
//      两条。
//   3. ⚠ 但要说实话：写 `0xFFFFF800u` **编出来一模一样**。因为后端的 loadcon()
//      先把常量截成 int32_t（myrisc32/emit.c:202 `n = (int32_t)n;`），
//      于是 0xFFFFF800 也被判成"16 位内"、照样发一条 `li`。
//      负偏移在这里是**风格**（与 devices/*/ 下既有的 uart.h / soft_i2c.h 一致，
//      而且让"这个地址一条 addi 就够"这件事看得见），不是性能差异。
//      **不要**为了它去改已经写好的代码。
//
// 用法
// ----
//   #include "mmio.h"
//   INTR_IRQS = 1u;              // 写 1 清 irq0
//   TIMER0_LOAD = 27000u;        // 1ms @ 27MHz
//
// 值宏与寄存器宏分节：寄存器宏是**左值**（可读可写），`_BIT` / `_MASK` 是位值。
//
// 地址出处
// --------
//   内存图与设备号：rtl-design/north_bridge_v2.v 文件头「设备端口编号」
//   intr_ctrl 寄存器：rtl-design/intr_ctrl.v 文件头「地址分区」
//   GPIO 寄存器：devices/gpio_reg.v 文件头
//   定时器寄存器：devices/timers/hsbus_timer.v 文件头「寄存器映射」
//   中断号接线：rtl-design/soc_v2.v 文件末「位号 = 中断号」
//   ⚠ 改内存图/设备时必须回来改这里 —— 这份表是跟着上面那些文件抄的。
//=============================================================================
#ifndef MYRISC32_MMIO_H
#define MYRISC32_MMIO_H

//=============================================================================
// 1. 内存图
//=============================================================================
//   0x0000_0000 - 0x0000_3FFF   block0   16K   ❌ 恒 CPU（bootcode + 全局量 + 栈）
//   0x0000_4000 - 0x0000_4FFF   data1     4K   own[1]
//   0x0000_5000 - 0x0000_5FFF   data2     4K   own[2]
//   0x0000_6000 - 0x0000_6FFF   data3     4K   own[3]
//   0x0000_7000 - 0x0000_7FFF   data4     4K   own[4]
//   0x0000_8000 - 0xFFFF_7FFF   **未译码空洞**
//   0xFFFF_8000 - 0xFFFF_FFFF   MMIO      32K
//
//   ⚠ 空洞是"**静默成功**"的：北桥对未译码地址返回 done=ready=1 / rdata=0。
//     往空洞里写不报错、只是全丢；往空洞里当栈用，症状是"能跑，但一用栈就算错"。
//     地址算错时**不会崩**，这才是最坑的地方。
#define MEM_BLOCK0  0x00000000u
#define MEM_DATA1   0x00004000u
#define MEM_DATA2   0x00005000u
#define MEM_DATA3   0x00006000u
#define MEM_DATA4   0x00007000u
#define MEM_TOP     0x00008000u		// 空洞起点；可用 RAM 到此为止

// 栈顶：crt0 把 sp 设成 0x4000（= MEM_DATA1）向下生长。
//   ⚠ 这是**内存图的属性，不是编译器的属性**，改内存图要同步改
//      tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s 与这里。
#define STACK_TOP   0x00004000u

//=============================================================================
// 2. MMIO 设备基址（设备号见 north_bridge_v2.v）
//=============================================================================
#define INTR_BASE   (-0x1000)	// 0xFFFF_F000  设备 5  ❌ 恒 CPU
#define UART1_BASE  (-0x0C00)	// 0xFFFF_F400  设备 6  own[6]
#define GPIO_BASE   (-0x0800)	// 0xFFFF_F800  设备 7  own[7]
#define TIMER_BASE  (-0x1400)	// 0xFFFF_EC00  设备 10 ❌ 恒 CPU
#define DMA_BASE    (-0x0400)	// 0xFFFF_FC00  设备 8  ❌ 恒 CPU
#define BUSCTL_BASE (-0x03E0)	// 0xFFFF_FC20  设备 9  ❌ 恒 CPU
// UART1 的寄存器映射见 devices/std-uart/uart.h；DMA 见 doc/dma-design.md；
// 这里只列基址，不重复抄它们的寄存器（抄两份必然有一份先烂）。

//=============================================================================
// 3. intr_ctrl（中断控制器 @ 0xFFFF_F000）—— 1KB 窗口
//=============================================================================
//   0x000 - 0x01F   控制/状态寄存器（8 槽）
//   0x020 - 0x3DF   ISR 向量表 4*N_IRQ（N_IRQ = 8 -> 0x20..0x3F）
//   0x3E0 - 0x3FF   附属寄存器区（贴窗口顶部，加新寄存器不会挤到向量表）
#define INTR_GLOBAL_EN  (*(volatile unsigned *)(INTR_BASE + 0x00))	// 全局中断使能（写 1 开）
#define INTR_ISR_EN     (*(volatile unsigned *)(INTR_BASE + 0x04))	// 每个中断源的使能位
#define INTR_TRIG_TYPE  (*(volatile unsigned *)(INTR_BASE + 0x08))	// 0 = 电平触发，1 = 边沿触发
#define INTR_IRQS       (*(volatile unsigned *)(INTR_BASE + 0x0C))	// **写 1 清除**（W1C），读 = 挂起位
#define INTR_SW_TRIG    (*(volatile unsigned *)(INTR_BASE + 0x10))	// 写：软件触发中断（写 1 置位）
#define INTR_ID         (*(volatile unsigned *)(INTR_BASE + 0x10))	// 读：当前中断号（只读，同地址）
#define INTR_ISR_ENTRY  (*(volatile unsigned *)(INTR_BASE + 0x14))	// 读：当前中断入口（只读）
#define INTR_IRET_ADDR  (*(volatile unsigned *)(INTR_BASE + 0x3E0))	// iret 返回地址，**可读可写**
// 下一次 iret 之后的中断使能（**只影响 iret**，写它的时候不会立刻开中断）——
// "开中断"和"进线程"因此是同一条 iret 做的事，中间没有能被打断的窗口。
// 复位值是 1（iret = "返回之后中断是开的"），所以线程程序**不需要写它**；
// 要派一个"关着中断跑"的线程才写 0。
#define INTR_IRET_GLB_EN (*(volatile unsigned *)(INTR_BASE + 0x3E4))
#define INTR_ISR_VEC(n) (*(volatile unsigned *)(INTR_BASE + 0x20 + 4 * (n)))	// isr_addr[n]

// ⚠ INTR_SW_TRIG / INTR_ID 是**同一个地址**的写/读两面（intr_ctrl.v 的 0x10 槽），
//   用两个名字是为了让代码自解释；别以为有两个寄存器。

// ⚠ INTR_IRQS 是**粘滞**的，只有写 1 才清（intr_ctrl.v:193）。ISR 里不清它，
//   `iret` 之后会立刻重入同一个中断 —— 任务一行都跑不到。
#define IRQ_BIT(n)  (1u << (n))
#define IRQ_ALL_BITS 0xFFu		// 8 个中断源的全 1 掩码（N_IRQ = 8）

// 中断号（位号 = intr_ctrl 的 irq_lines 位，接线见 soc_v2.v 文件末）
//   ⚠ 0 / 1 是**共用**的：片上定时器通道 0/1 和外部 exti[0]/exti[1] 并在一起。
#define IRQ_TIMER0      0	// exti[0] | timer_irq0
#define IRQ_TIMER1      1	// exti[1] | timer_irq1
#define IRQ_EXTI2       2
#define IRQ_EXTI3       3
#define IRQ_EXTI4       4
#define IRQ_UART1_RX    5
#define IRQ_UART1_TX    6
#define IRQ_DMA         7

//=============================================================================
// 4. GPIO（@ 0xFFFF_F800）—— 两个 8 位准双向口，同一个设备
//=============================================================================
#define GPIO0_ODR   (*(volatile unsigned *)(GPIO_BASE + 0x00))	// P0 输出数据（写 0 强拉低 / 写 1 释放）
#define GPIO0_IDR   (*(volatile unsigned *)(GPIO_BASE + 0x04))	// P0 引脚真实电平（两级同步后）
#define GPIO1_ODR   (*(volatile unsigned *)(GPIO_BASE + 0x08))	// P1 输出数据（板载 TF 卡槽 + 排针）
#define GPIO1_IDR   (*(volatile unsigned *)(GPIO_BASE + 0x0C))	// P1 引脚真实电平

// 板载 LED0..LED3 镜像 P0 的 ODR[3:0]（tops/dbg/pico_dbg_top.v: `assign led = gpio_odr[3:0]`），
// **低电平点亮** —— ODR 里那一位写 0 = 亮，写 1 = 灭。
// ⚠ P0 的 ODR[7:4] 是 LCD_DEN + MAX98357A 的 I2S 三根线（tops/dbg/dbg.cst），
//   动 LED 时**只能碰低 4 位**，否则会把 I2S/LCD 一起搅了。
#define GPIO0_LED_MASK      0x0Fu
#define GPIO0_LED_BIT(k)    (1u << (k))		// k = 0..3 -> LED0..LED3
#define GPIO0_LED_ALL_OFF   0x0Fu		// 低电平点亮：全 1 = 全灭
#define GPIO0_LED_ALL_ON    0x00u
#define GPIO0_OTHER_MASK    0xF0u		// LCD_DEN + I2S，**别动**

//=============================================================================
// 5. 定时器 / 计数器（@ 0xFFFF_EC00）—— 两个通道共用一个总线口
//=============================================================================
//   通道 0：+0x00..+0x0C     通道 1：+0x10..+0x1C     +0x20 以上是空槽
#define TIMER0_CTRL   (*(volatile unsigned *)(TIMER_BASE + 0x00))
#define TIMER0_LOAD   (*(volatile unsigned *)(TIMER_BASE + 0x04))	// 重载值；EN 0->1 且 COUNT==0 时自动装载
#define TIMER0_COUNT  (*(volatile unsigned *)(TIMER_BASE + 0x08))	// 当前值，可读可写
#define TIMER0_STATUS (*(volatile unsigned *)(TIMER_BASE + 0x0C))	// 到期标志，**写 1 清除**（W1C）
#define TIMER1_CTRL   (*(volatile unsigned *)(TIMER_BASE + 0x10))
#define TIMER1_LOAD   (*(volatile unsigned *)(TIMER_BASE + 0x14))
#define TIMER1_COUNT  (*(volatile unsigned *)(TIMER_BASE + 0x18))
#define TIMER1_STATUS (*(volatile unsigned *)(TIMER_BASE + 0x1C))

// CTRL 位（devices/timers/hsbus_timer.v 文件头「寄存器映射」）
#define TIMER_EN         (1u << 0)	// 1 = 计数中
#define TIMER_PERIODIC   (1u << 1)	// 0 = 单次，1 = 周期
#define TIMER_IE         (1u << 2)	// 1 = 允许中断输出到 irq
#define TIMER_SRC_EXT    (1u << 3)	// 0 = 内部时钟（每 clk 减 1），1 = 外部 cnt_in 边沿
#define TIMER_EDGE_FALL  (1u << 4)	// 仅计数器模式：引脚边沿极性
#define TIMER_STATUS_EXPIRED (1u << 0)	// STATUS 的到期位（W1C）

// ⚠ 定时器的 `irq = IE && EXPIRED`（hsbus_timer.v:168）是**电平且粘滞**的。
//   ISR 里必须写 `TIMER0_STATUS = TIMER_STATUS_EXPIRED;` 把电平撤掉 ——
//   只清 intr_ctrl 的挂起位是不够的，下一拍电平还在、会被重新置起来。
//   两处都清才是完整的一步（参考实现：test-instr/autotest/timer_cpu.asm:124,127）。
//
// 27MHz 时钟下 1 毫秒的 LOAD 值（= 27e6 / 1000）。
//   ⚠ **别**写成带乘法的宏（`MS_TO_LOAD(ms)` 之类）：默认构建里乘除单元可能
//     被裁掉（rtl-design/alu.v:62 的 USE_MULDIV），`ms * 27000` 会编出 `mulu`，
//     仿真里那条指令的语义取决于有没有 -D USE_MULDIV。宁可手算成常量。
#define TIMER_LOAD_1MS  27000u
//
// 1ms @ 27MHz 的 LOAD：
//   #define TIMER_LOAD_1MS  27000u

#endif // MYRISC32_MMIO_H
