/*=============================================================================
 * i2c_find.c -- 用软 I2C 库遍历 (SCL,SDA) 引脚对，找出从机接在哪两根上
 *
 *   python3 tops/dbg/dbg_host.py --port /dev/ttyUSB1 \
 *       --prog devices/mpu6050/i2c_find.c --secs 30
 *   # 输出走用户串口（CH340，115200）
 *
 * 干什么
 * ------
 *   1. 8 根脚全释放，逐根打印 IDR —— **释放时为 1 的脚就是有外部上拉的脚**；
 *   2. 遍历所有有序对 (scl, sda)、scl≠sda，**跳过电气上不成立的对**（见下），
 *      各扫 0x08..0x77。从机接在这 8 根里的任意两根上、且已上电，就会打印
 *      "FOUND scl=.. sda=.. addr=.."。
 *
 * ⚠ 为什么必须检查"两根线在释放时都读高"
 * ---------------------------------------
 *   本板 .cst 里 8 根 gpio 全是 PULL_MODE=NONE。**没有上拉的脚，ODR 释放后
 *   是悬空的、电平随机**：实测 gpio[4] 空闲时读 1、被 I2C 折腾几下之后又读 0。
 *   而 I2C 的 ACK 判据就是"读 SDA 是否为低"，悬空脚读 0 会被当成 ACK ——
 *   于是每一对引脚都"扫得到所有地址"，结果全是假的。
 *   所以这里先用库的 si2c_lines_ok() 过一遍：两根线释放后都读 1 才扫。
 *
 * 用在哪
 * ------
 *   板上 .cst 里的 79/86/49/55/48/51/54/56 是 **FPGA 球号**，和排针丝印上的
 *   位置编号不是一回事。按丝印接完线却怎么都不 ACK 时，跑这个把"到底在哪
 *   两根"测出来。
 *
 *   ⚠ 它会驱动全部 8 根脚（含 WS2812 / I2S / LCD 那几根）。只适合排查接线。
 *
 *   ⚠⚠ 而且**乱扫会把真器件喂坏**：当 SCL/SDA 用了错的引脚时，真器件那条总线
 *   上会出现一堆"SCL 高时 SDA 乱跳"的假 START/STOP 序列。实测跑完一轮之后
 *   MPU6050 会一直不应答，**连总线恢复到空闲高也救不回来，必须给从机断电重上电**。
 *   所以：① 尽量在**刚上电时先跑它**；② 跑完发现主程序报 no ACK 时，先给从机
 *   断电重上电再判断，别急着怀疑代码。
 *===========================================================================*/

#define SI2C_DLY 8
#include "../soft-i2c/soft_i2c.h"

#define UART_DATA (*(volatile unsigned int *)(-0xC00))
#define UART_DIV  (*(volatile unsigned int *)(-0xBFC))
#define UART_STAT (*(volatile unsigned int *)(-0xBF8))

static void putc_(int c)
{
	while ((UART_STAT & 1u) == 0) {
	}
	UART_DATA = (unsigned int)(c & 0xFF);
}

static void puts_(char *s)
{
	while (*s)
		putc_((int)*s++);
}

static void hex2(unsigned int v)
{
	int d = (int)((v >> 4) & 0xF);
	putc_(d < 10 ? ('0' + d) : ('a' + d - 10));
	d = (int)(v & 0xF);
	putc_(d < 10 ? ('0' + d) : ('a' + d - 10));
}

static void dec(int v)
{
	unsigned int pw[10];
	int np = 0, d, neg = 0;
	unsigned int p = 1, u, hi;

	if (v < 0) {
		neg = 1;
		u = ~(unsigned int)v + 1u;
	} else {
		u = (unsigned int)v;
	}
	while (1) {
		pw[np++] = p;
		hi = (p << 3) + (p << 1);
		if (hi > u || hi < p || np >= 10)
			break;
		p = hi;
	}
	if (neg)
		putc_('-');
	while (np) {
		p = pw[--np];
		d = 0;
		while (u >= p) {
			u = u - p;
			d = d + 1;
		}
		putc_('0' + d);
	}
}

/* 扫一对引脚：返回命中的地址个数；电气上不成立（有脚没上拉）返回 -1。 */
static int scan_pair(int scl, int sda)
{
	int a, n = 0;

	/* 先把 8 根脚**全部**释放：上一对扫完可能把别的脚留在拉低状态，
	 * 而真器件正好挂在其中某根上的话，会被再次拽住（甚至卡在半事务里）。 */
	SI2C_GPIO_ODR = 0xFF;
	si2c_config(scl, sda, SI2C_DLY);
	si2c_init();
	if (!si2c_lines_ok())
		return -1;		/* 悬空脚会被误判成 ACK，直接跳过 */
	puts_("  try scl=gpio["); dec(scl); puts_("] sda=gpio["); dec(sda); puts_("]\r\n");
	for (a = 0x08; a < 0x78; a = a + 1) {
		if (si2c_probe((unsigned char)a)) {
			puts_("  FOUND scl=gpio["); dec(scl);
			puts_("] sda=gpio["); dec(sda);
			puts_("] addr=0x"); hex2((unsigned int)a);
			puts_("\r\n");
			n = n + 1;
		}
	}
	return n;
}

static void show_idle(void)
{
	int i;
	puts_("idle (ODR=FF) IDR per pin:\r\n");
	for (i = 0; i < 8; i = i + 1) {
		puts_("  gpio["); dec(i); puts_("] = ");
		dec((int)((SI2C_GPIO_IDR >> i) & 1u));
		puts_("\r\n");
	}
}

void main(void)
{
	int i, j, n = 0, skipped = 0, r;

	UART_DIV = 233;
	SI2C_GPIO_ODR = 0xFF;		/* 8 根脚全部释放 */

	puts_("\r\n=== I2C pin finder（用 soft_i2c 库）===\r\n");
	show_idle();

	puts_("scanning pin pairs with both lines pulled up, addr 0x08..0x77 ...\r\n");
	n = scan_pair(3, 2);			/* 先单独试已知好的一对 */
	puts_("  [only 3,2] hits="); dec(n); puts_("\r\n");
	for (i = 0; i < 8; i = i + 1) {
		for (j = 0; j < 8; j = j + 1) {
			if (i == j)
				continue;
			r = scan_pair(i, j);
			if (r < 0)
				skipped = skipped + 1;
			else
				n = n + r;
		}
	}
	if (n == 0)
		puts_("  (no device on any usable pin pair)\r\n");
	puts_("done, hits = "); dec(n);
	puts_(", skipped pairs = "); dec(skipped);
	puts_("\r\n");

	SI2C_GPIO_ODR = 0xFF;
	for (;;) {
	}
}
