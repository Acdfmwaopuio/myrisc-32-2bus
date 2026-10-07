//=============================================================================
// threads/mmio.h —— 【转发头】寄存器表已经按设备拆开了，这里只为**已有代码**保留
//
// 新代码请直接包含你用到的那一份，别从这个壳里拿：
//     devices/mem_map.h           内存图 + 各设备基址（唯一一份地址真相）
//     devices/gpio.h              GPIO（RTL: devices/gpio_reg.v）
//     devices/timers/timers.h     定时器（RTL: devices/timers/hsbus_timer.v）
//     devices/intr_ctrl.h         中断控制器 + 中断号（RTL: rtl-design/intr_ctrl.v）
//     devices/std-uart/uart.h     用户串口
//
// 为什么留这个壳：threads/ 下已有的 blink2.c / repro.c / repro_sim.c 都写的
// `#include "mmio.h"`（靠 threads/build.sh 的 `-I threads`），一次全改没必要，
// 而且手写的 threads/handwr/ 也可能正引用着它。
//
// 从 threads/ 这个位置能直接写 `../devices/...` —— 引号包含先按**包含者所在
// 目录**查找，所以这个壳不依赖任何 -I 参数。
//=============================================================================
#ifndef MYRISC32_MMIO_H
#define MYRISC32_MMIO_H

#include "../devices/mem_map.h"
#include "../devices/gpio.h"
#include "../devices/timers/timers.h"
#include "../devices/intr_ctrl.h"

#endif // MYRISC32_MMIO_H
