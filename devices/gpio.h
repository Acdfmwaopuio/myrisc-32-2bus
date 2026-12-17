#ifndef MYRISC32_GPIO_H
#define MYRISC32_GPIO_H

#include "mem_map.h"

// 两个 8 位准双向口，同一个设备
#define GPIO0_ODR   (*(volatile unsigned *)(GPIO_BASE + 0x00))	// P0 输出数据（写 0 强拉低 / 写 1 释放）
#define GPIO0_IDR   (*(volatile unsigned *)(GPIO_BASE + 0x04))	// P0 引脚真实电平（两级同步后）
#define GPIO1_ODR   (*(volatile unsigned *)(GPIO_BASE + 0x08))	// P1 输出数据（板载 TF 卡槽 + 排针）
#define GPIO1_IDR   (*(volatile unsigned *)(GPIO_BASE + 0x0C))	// P1 引脚真实电平

#define GPIO0_LED_MASK      0x0Fu
#define GPIO0_LED_BIT(k)    (1u << (k))		// k = 0..3 -> LED0..LED3
#define GPIO0_LED_ALL_OFF   0x0Fu		// 低电平点亮：全 1 = 全灭
#define GPIO0_LED_ALL_ON    0x00u
#define GPIO0_OTHER_MASK    0xF0u		// LCD_DEN + I2S，**别动**

#endif // MYRISC32_GPIO_H
