#ifndef MYRISC32_MEM_MAP_H
#define MYRISC32_MEM_MAP_H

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

/* 2. MMIO 设备基址（设备号见 rtl-design/north_bridge_v2.v） */
#define INTR_BASE   (-0x1000)	// 0xFFFF_F000  设备 5  ❌ 恒 CPU
#define UART1_BASE  (-0x0C00)	// 0xFFFF_F400  设备 6  own[6]
#define GPIO_BASE   (-0x0800)	// 0xFFFF_F800  设备 7  own[7]
#define TIMER_BASE  (-0x1400)	// 0xFFFF_EC00  设备 10 ❌ 恒 CPU
#define DMA_BASE    (-0x0400)	// 0xFFFF_FC00  设备 8  ❌ 恒 CPU
#define BUSCTL_BASE (-0x03E0)	// 0xFFFF_FC20  设备 9  ❌ 恒 CPU
// UART1 的寄存器映射见 devices/std-uart/uart.h；DMA 见 doc/dma-design.md；
// 这里只列基址，不重复抄它们的寄存器（抄两份必然有一份先烂）。

#endif // MYRISC32_MEM_MAP_H
