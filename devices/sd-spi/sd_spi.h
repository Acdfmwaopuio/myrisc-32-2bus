/*=============================================================================
 * sd_spi.h -- SD 卡 SPI 模式：命令帧 + 读块
 *
 *   #include "../soft-spi/soft_spi.h"
 *   #include "sd_spi.h"
 *
 *   if (!sd_init()) ...                       // CMD0 -> CMD8 -> ACMD41 -> CMD58
 *   if (!sd_read_block(2048, buf)) ...
 *
 * 定位
 * ----
 *   这一层只管"把一块 512 字节从卡上搬进内存"，**不认识文件系统**。
 *   FAT32 在 fat32.h 里，它只依赖下面这个原语：
 *
 *       int sd_read_block(unsigned int blk, unsigned char *buf)
 *
 *   所以 fat32.h 可以脱离 SPI 单独测 —— 宿主机上给个"从镜像文件读"的假
 *   sd_read_block 就能把整个 FAT 解析跑一遍（见 test_fat32_host.c）。
 *
 * **本库不打印任何东西。** 当初这些诊断是直接 uart_puts 在 sd_init 里的，
 * 于是库就绑死了 UART、也没法在宿主机上跑。现在改成把过程量放进 sd_t_*
 * 全局，调用者想打什么自己打（bootloader 就一个字节都不打，只看 LED）。
 *
 * 两条踩过的坑（都在这里挡着）
 * --------------------------
 *   1. **CMD 的 CRC7 必须是真算的**，不能图省事发 0xFF。卡会回 R1=0x09
 *      （COM CRC ERROR），ACMD41 永远出不了 idle，现象是"卡不响应"。
 *      SPI 模式下只有 CMD0/CMD8 强制查 CRC，但卡实际会查所有命令 —— 别赌。
 *   2. **CCS 决定寻址方式**：CMD58 的 OCR 里 bit30 是 CCS。
 *      CCS=1（SDHC/SDXC，**包括这张 240MB 的小卡**）命令参数就是**块号**；
 *      CCS=0（SDSC）命令参数是**字节地址 = 块号 * 512**。
 *      搞错的现象是"卡有响应但读回来的全是垃圾"。
 *===========================================================================*/

#ifndef SD_SPI_H
#define SD_SPI_H

/* soft_spi.h 的 sospi_* 必须在 #include 本文件之前就位（真机上是
 * ../soft-spi/soft_spi.h；宿主机测试里是假的）。 */

#ifndef SD_SECTOR_SIZE
#define SD_SECTOR_SIZE 512
#endif

/*----------------------------------------------------------------------------
 * init 过程量：库自己不打字，留给调用者打印
 *--------------------------------------------------------------------------*/
static unsigned int  sd_t_cmd0_r1      = 0;	/* 期望 0x01 */
static unsigned int  sd_t_cmd8_r1      = 0;	/* 期望 0x00（老卡可能 0x05/0xFF） */
static unsigned char sd_t_cmd8_r7[4]   = {0, 0, 0, 0};
static unsigned int  sd_t_acmd41_loops = 0;
static unsigned int  sd_t_cmd58_r1     = 0;
static unsigned int  sd_t_ocr          = 0;
static unsigned int  sd_ccs            = 1;	/* 1 = 块寻址，0 = 字节寻址 */

/*----------------------------------------------------------------------------
 * CRC7：多项式 x^7 + x^3 + 1 = 0x09，结果左移一位再补结束位 1
 *
 *   ⚠ 图省事发 0xFF 的后果见文件头第 1 条。
 *--------------------------------------------------------------------------*/
static unsigned int sd_crc7(const unsigned int *b, int n)
{
	unsigned int crc = 0;
	int k, i;

	for (k = 0; k < n; k = k + 1) {
		unsigned int v = b[k] & 0xFFu;
		for (i = 7; i >= 0; i = i - 1) {
			unsigned int t = ((crc >> 6) & 1u) ^ ((v >> i) & 1u);
			crc = (crc << 1) & 0x7Fu;
			if (t)
				crc = crc ^ 0x09u;
		}
	}
	return (crc << 1) | 1u;
}

/* 发一个命令帧，返回 R1。**CS 必须已经拉低**（调用者的 sospi_begin()）。 */
static unsigned int sd_cmd(unsigned int cmd, unsigned int arg)
{
	unsigned int fb[5], r1;
	int i;

	fb[0] = 0x40u | (cmd & 0x3Fu);
	fb[1] = (arg >> 24) & 0xFFu;
	fb[2] = (arg >> 16) & 0xFFu;
	fb[3] = (arg >>  8) & 0xFFu;
	fb[4] =  arg        & 0xFFu;

	sospi_xfer(0xFFu);			/* 命令前的 8 个空时钟 */
	for (i = 0; i < 5; i = i + 1)
		sospi_xfer(fb[i]);
	sospi_xfer(sd_crc7(fb, 5));

	/* R1 最多可能晚 NCR 个字节才来，给足 16 次 */
	r1 = 0xFFu;
	for (i = 0; i < 16; i = i + 1) {
		r1 = sospi_xfer(0xFFu);
		if ((r1 & 0x80u) == 0)
			break;
	}
	return r1;
}

/* 块号 -> 命令参数。SDSC（CCS=0）要乘 512，SDHC/SDXC 直接给块号。 */
static unsigned int sd_blk_arg(unsigned int blk)
{
	if (sd_ccs)
		return blk;
	return blk << 9;
}

/*----------------------------------------------------------------------------
 * 读一块
 *--------------------------------------------------------------------------*/

/* 把一个 512 字节块读进 buf。返回 1 = 成功。
 * 这是给 fat32.h 用的原语，也是宿主机测试要替换掉的那一个。 */
static int sd_read_block(unsigned int blk, unsigned char *buf)
{
	unsigned int r1, tok;
	int i;

	sospi_begin();
	r1 = sd_cmd(17u, sd_blk_arg(blk));	/* CMD17 = READ_SINGLE_BLOCK */
	if (r1 != 0x00u) {
		sospi_end();
		return 0;
	}
	/* 数据起始令牌 0xFE。卡在读完上一块和发令牌之间可能磨蹭很久
	 * （写内部缓存、擦除……），所以这个等待必须给得很大。 */
	tok = 0xFFu;
	for (i = 0; i < 200000; i = i + 1) {
		tok = sospi_xfer(0xFFu);
		if (tok != 0xFFu)
			break;
	}
	if (tok != 0xFEu) {
		sospi_end();
		return 0;
	}
	sospi_recv(buf, SD_SECTOR_SIZE);
	sospi_xfer(0xFFu);			/* CRC16 高 */
	sospi_xfer(0xFFu);			/* CRC16 低 */
	sospi_end();
	return 1;
}

/*----------------------------------------------------------------------------
 * 初始化：CMD0 -> CMD8 -> ACMD41(循环) -> CMD58
 *--------------------------------------------------------------------------*/
static void sd_r7(unsigned char *ex)
{
	int i;
	sospi_recv(ex, 4);
	for (i = 0; i < 4; i = i + 1)
		sd_t_cmd8_r7[i] = ex[i];
}

static int sd_init(void)
{
	unsigned int r1, i;
	unsigned char ex[4];

	sospi_init();				/* CS 释放、SCK 空闲、灌 80 个时钟 */

	/* ---- CMD0：进 SPI 模式，期望 R1 = 0x01（idle）---- */
	sospi_begin();
	r1 = sd_cmd(0u, 0x00000000u);
	sd_t_cmd0_r1 = r1;
	if (r1 != 0x01u) {
		sospi_end();
		return 0;
	}

	/* ---- CMD8：探电压范围 + 让老卡原形毕露 ----
	 * 参数 0x1AA = 2.7-3.6V + check pattern 0xAA，回 R7（R1 + 4 字节）。 */
	r1 = sd_cmd(8u, 0x000001AAu);
	sd_t_cmd8_r1 = r1;
	if ((r1 & 0x80u) == 0u)
		sd_r7(ex);
	sospi_end();

	/* ---- ACMD41：等卡出 idle。先 CMD55 声明"下一条是 ACMD" ----
	 * HCS 位（arg 的 bit30）要置上，否则 SDHC 不会进块寻址。
	 * 循环次数给 128 —— 冷启动时卡内部上电要一会儿。 */
	r1 = 0xFFu;
	for (i = 0; i < 128u; i = i + 1) {
		sospi_begin();
		r1 = sd_cmd(55u, 0u);
		if (r1 <= 0x01u)
			r1 = sd_cmd(41u, 0x40100000u);
		sospi_end();
		if (r1 == 0x00u)
			break;
	}
	sd_t_acmd41_loops = i;
	if (r1 != 0x00u)
		return 0;

	/* ---- CMD58：拿 OCR，bit30 = CCS 决定寻址方式（见文件头第 2 条）---- */
	sospi_begin();
	r1 = sd_cmd(58u, 0u);
	sd_t_cmd58_r1 = r1;
	if ((r1 & 0x80u) == 0u) {
		sospi_recv(ex, 4);
		sd_t_ocr = ((unsigned int)ex[0] << 24) | ((unsigned int)ex[1] << 16)
		         | ((unsigned int)ex[2] <<  8) |  (unsigned int)ex[3];
		sd_ccs = (sd_t_ocr & 0x40000000u) ? 1u : 0u;
	}
	sospi_end();
	return 1;
}

#endif /* SD_SPI_H */
