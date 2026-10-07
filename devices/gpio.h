//=============================================================================
// devices/gpio.h —— GPIO 寄存器表
//
// 地址出处：设备基址见 devices/mem_map.h（GPIO_BASE），寄存器分区抄自
//           RTL devices/gpio_reg.v 文件头，改 RTL 时必须回来改这里。
//=============================================================================
#ifndef MYRISC32_GPIO_H
#define MYRISC32_GPIO_H

#include "mem_map.h"

// 两个 8 位准双向口，同一个设备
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

#endif // MYRISC32_GPIO_H
