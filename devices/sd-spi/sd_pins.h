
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

#define SD_CLK_BIT 0	/* P1[0] = pin 83 = SDIO_CLK */
#define SD_CMD_BIT 1	/* P1[1] = pin 82 = SDIO_CMD */
#define SD_D0_BIT  2	/* P1[2] = pin 84 = SDIO_D0  */
#define SD_D3_BIT  3	/* P1[3] = pin 81 = SDIO_D3  */
#define SD_D1_BIT  4	/* P1[4] = pin 85 = SDIO_D1  */
#define SD_D2_BIT  5	/* P1[5] = pin 80 = SDIO_D2  */

#endif /* SD_PINS_H */
