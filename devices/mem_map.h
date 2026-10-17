//=============================================================================
// devices/mem_map.h —— MyRISC-32 SoC 的内存图与 MMIO 设备基址
//
// 地址从哪里来
// ------------
//   内存图与设备号：rtl-design/north_bridge_v2.v 文件头「设备端口编号」
//   具体寄存器**不在这里**，在各自设备的头里：
//       GPIO    devices/gpio.h                (RTL: devices/gpio_reg.v)
//       TIMER   devices/timers/timers.h       (RTL: devices/timers/hsbus_timer.v)
//       INTR    devices/intr_ctrl.h           (RTL: rtl-design/intr_ctrl.v)
//       UART1   devices/std-uart/uart.h       (RTL: devices/std-uart/uart_dev.v)
//       DMA     doc/dma-design.md             (RTL: rtl-design/dma_ctrl.v)
//   ⚠ 改内存图/设备号时必须回来改这里 —— 这份表是跟着 north_bridge_v2.v 抄的。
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
//=============================================================================
#ifndef MYRISC32_MEM_MAP_H
#define MYRISC32_MEM_MAP_H

//=============================================================================
// 1. 内存图
//=============================================================================
//   0x0000_0000 - 0x0000_3FFF   block0   16K   ❌ 恒 CPU（bootcode + 全局量 + 栈）
//   0x0000_4000 - 0x0000_5FFF   data1     8K   own[1]
//   0x0000_6000 - 0x0000_7FFF   data2     8K   own[2]
//   0x0000_8000 - 0x0000_9FFF   data3     8K   own[3]   ⚠ 超出 r0 直连区
//   0x0000_A000 - 0x0000_BFFF   data4     8K   own[4]   ⚠ 超出 r0 直连区
//   0x0000_C000 - 0xFFFF_7FFF   **未译码空洞**
//   0xFFFF_8000 - 0xFFFF_FFFF   MMIO      32K
//
//   ⚠ data1-4 在 2026-10-17 由 4K 加深到 8K（BSRAM 块数不变：4K 深度时每个字节
//     写组只占半块）。地址见 doc/dma-design.md §3.1。
//   ⚠ data3/data4 在 0x8000 以上，`lw/sw off(r0)` 够不到，必须用基址寄存器。
//   ⚠ 空洞是"**静默成功**"的：北桥对未译码地址返回 done=ready=1 / rdata=0。
//     往空洞里写不报错、只是全丢；往空洞里当栈用，症状是"能跑，但一用栈就算错"。
//     地址算错时**不会崩**，这才是最坑的地方。
#define MEM_BLOCK0  0x00000000u
#define MEM_DATA1   0x00004000u
#define MEM_DATA2   0x00006000u
#define MEM_DATA3   0x00008000u
#define MEM_DATA4   0x0000A000u
#define MEM_TOP     0x0000C000u		// 空洞起点；可用 RAM 到此为止

// 栈顶：crt0 把 sp 设成 0x4000（= MEM_DATA1）向下生长。
//   ⚠ 这是**内存图的属性，不是编译器的属性**，改内存图要同步改
//      tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s 与这里。
#define STACK_TOP   0x00004000u

//=============================================================================
// 2. MMIO 设备基址（设备号见 rtl-design/north_bridge_v2.v）
//=============================================================================
#define INTR_BASE   (-0x1000)	// 0xFFFF_F000  设备 5  ❌ 恒 CPU
#define UART1_BASE  (-0x0C00)	// 0xFFFF_F400  设备 6  own[6]
#define GPIO_BASE   (-0x0800)	// 0xFFFF_F800  设备 7  own[7]
#define TIMER_BASE  (-0x1400)	// 0xFFFF_EC00  设备 10 ❌ 恒 CPU
#define DMA_BASE    (-0x0400)	// 0xFFFF_FC00  设备 8  ❌ 恒 CPU
#define BUSCTL_BASE (-0x03E0)	// 0xFFFF_FC20  设备 9  ❌ 恒 CPU
// UART1 的寄存器映射见 devices/std-uart/uart.h；DMA 见 doc/dma-design.md；
// 这里只列基址，不重复抄它们的寄存器（抄两份必然有一份先烂）。

#endif // MYRISC32_MEM_MAP_H
