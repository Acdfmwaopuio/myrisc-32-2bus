/*=============================================================================
 * sd_pins.h -- 板载 TF 卡槽的软 SPI 引脚/寄存器映射（**单一真相**）
 *
 *   在 #include "../soft-spi/soft_spi.h" **之前** #include 本文件。
 *   （soft_spi.h 里那些配置项都是 #ifndef，所以这里先定义就生效。）
 *
 * 硬件
 * ----
 *   TF 卡走**板载卡槽 J7**，挂在 GPIO 的第二口 P1 上（不是 P0 排针那套了）。
 *   P1 是同一个 GPIO 设备（设备 7）的第二口：
 *       P1 ODR = 0xFFFF_F808（偏移 -0x7F8）
 *       P1 IDR = 0xFFFF_F80C（偏移 -0x7F4）
 *   北桥把整个 0xFFFF_F800 槽都译给设备 7，所以这两个地址不用改北桥
 *   （见 rtl-design/soc_v2.v 与 devices/gpio_reg.v）。
 *
 *   位序（由 tops/dbg/dbg.cst 的 gpio1[..] 约束固定）：
 *       P1[0] = pin 83 = SDIO_CLK -> SCK
 *       P1[1] = pin 82 = SDIO_CMD -> MOSI
 *       P1[2] = pin 84 = SDIO_D0  -> MISO
 *       P1[3] = pin 81 = SDIO_D3  -> CS
 *       P1[4] = pin 85 = SDIO_D1  （SPI 模式不用，保持释放）
 *       P1[5] = pin 80 = SDIO_D2  （SPI 模式不用，保持释放）
 *       P1[6] = pin 30 / P1[7] = pin 31（引到排针，本库不碰）
 *   即 P1[3:0] 正好是一整套 SPI，P1[5:4] 是 D1/D2。
 *
 * 电气（和之前外接模块那套的关键差别）
 * ------------------------------------
 *   板载卡槽的 CMD/D0/D1/D2/D3 板上各有一个 10K 上拉（R55/R56/R57/R53/R54），
 *   只有 **CLK 没有上拉**（只串了一个 22R 的 R49）。本 SoC 的 GPIO 又是准双向口
 *   "写 1 = 释放（高阻）"，所以：
 *       ★ dbg.cst 里 gpio1[0]（SCK）必须 PULL_MODE=UP，否则时钟抬不起来；
 *         其余几根靠板上 10K，dbg.cst 里是 PULL_MODE=NONE。
 *   D1/D2 靠 SOSPI_EXTRA_HIGH 保持"释放"，由板上 10K 拉到高。
 *===========================================================================*/

#ifndef SD_PINS_H
#define SD_PINS_H

/* GPIO P1 的两个寄存器（准双向：写 0 强拉低 / 写 1 释放） */
#define SOSPI_GPIO_ODR (*(volatile unsigned int *)(-0x7F8))	/* 0xFFFF_F808 */
#define SOSPI_GPIO_IDR (*(volatile unsigned int *)(-0x7F4))	/* 0xFFFF_F80C */

/* 位号（见文件头） */
#define SOSPI_SCK_BIT  0	/* P1[0] = pin 83 = SDIO_CLK */
#define SOSPI_MOSI_BIT 1	/* P1[1] = pin 82 = SDIO_CMD */
#define SOSPI_MISO_BIT 2	/* P1[2] = pin 84 = SDIO_D0  */
#define SOSPI_CS_BIT   3	/* P1[3] = pin 81 = SDIO_D3  */

/* SPI 模式不用 D1/D2，但必须保持高；P1[4]=pin85、P1[5]=pin80，释放即可
 * （板上 10K 上拉把它们拉高）。 */
#define SOSPI_EXTRA_HIGH ((1u << 4) | (1u << 5))

/*----------------------------------------------------------------------------
 * SD **原生模式**（1-bit / 4-bit）的角色名 —— 同一组引脚，换一种叫法。
 * 驱动在 devices/sd-native/sd_native.h。
 *
 * ⚠ SPI 模式和原生模式的角色是**交叉**的，抄串了就是"看起来在跑但读不到"：
 *       SPI 的 CS   <- 原生模式的 DAT3
 *       SPI 的 MISO <- 原生模式的 DAT0
 *       SPI 的 MOSI -> 原生模式的 CMD
 *   所以两边各留一套名字、不互相 #define，就是防手滑。
 *
 * 原生模式（尤其 4-bit）需要**全部六根**，这是它和 SPI 的另一个区别：
 * SPI 只用四根，D1/D2 挂着不用；4-bit 读的时候四条 DAT 都是输入。
 *--------------------------------------------------------------------------*/
#define SD_CLK_BIT 0	/* P1[0] = pin 83 = SDIO_CLK */
#define SD_CMD_BIT 1	/* P1[1] = pin 82 = SDIO_CMD */
#define SD_D0_BIT  2	/* P1[2] = pin 84 = SDIO_D0  */
#define SD_D3_BIT  3	/* P1[3] = pin 81 = SDIO_D3  */
#define SD_D1_BIT  4	/* P1[4] = pin 85 = SDIO_D1  */
#define SD_D2_BIT  5	/* P1[5] = pin 80 = SDIO_D2  */

#endif /* SD_PINS_H */
