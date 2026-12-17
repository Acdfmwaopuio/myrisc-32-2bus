/* 用户串口（UART1 @ 0xFFFF_F400，pin 73/74）。只发不收，省掉 RX 那半张表。 */
#define UART_NO_RX 1
#include "../std-uart/uart.h"

#define RES         ((volatile unsigned int *)0x7F00u)
#define WIN8        ((volatile unsigned char *)0x00800000u)
#define WIN32       ((volatile unsigned int *)0x00800000u)

#define TMR_CTRL    (*(volatile unsigned int *)(-0x1400))	/* 0xFFFF_EC00 */
#define TMR_LOAD    (*(volatile unsigned int *)(-0x13FC))
#define TMR_COUNT   (*(volatile unsigned int *)(-0x13F8))
#define CFG_STATUS  (*(volatile unsigned int *)(-0x17F8))	/* 0xFFFF_E808 */
#define CFG_REFDONE (*(volatile unsigned int *)(-0x17F4))	/* 0xFFFF_E80C */

static unsigned int fails;
static unsigned int chk_idx;
static unsigned int have_first;
static unsigned int f_idx, f_got, f_want;

static void chk(unsigned int got, unsigned int want)
{
	chk_idx = chk_idx + 1u;
	if (got != want) {
		fails = fails + 1u;
		if (have_first == 0u) {
			have_first = 1u;
			f_idx = chk_idx;
			f_got = got;
			f_want = want;
		}
	}
}

int main(void)
{
	unsigned int i, t0, t1, rd0, rd1, wr_cyc, rd_cyc, v;
	volatile unsigned int *up;

	RES[0] = 0x5A5A0001u;		/* "已开始" */

	/* 用户串口：DIV 一定要写（复位值 116 是给 13.5MHz 的，本板 27MHz 直连） */
	uart_init();
	uart_puts("SD32 CPU(C): start\r\n");

	/* 自由运行定时器（通道 0，每拍减 1）—— 量刷新周期和吞吐都靠它。
	 * 与 boot/bootloader.c 同一套写法：不写 LOAD/COUNT/CTRL 它不动。 */
	TMR_LOAD  = 0xFFFFFFFFu;
	TMR_COUNT = 0xFFFFFFFFu;
	TMR_CTRL  = 1u;

	/* 1. 对齐字：铺开写、读回 */
	{
		static const unsigned int offs[8] = {
			0x0u, 0x4u, 0x100u, 0x1000u,
			0x00010000u, 0x00100000u, 0x00400000u, 0x007FFFFCu
		};

		for (i = 0; i < 8u; i = i + 1u) {
			unsigned int a = offs[i];
			unsigned int w = 0xA5A50000u + a;

			WIN32[a >> 2] = w;
			chk(WIN32[a >> 2], w);
		}
	}

	/* 2. 非对齐字（窗口层拆两笔） */
	up = (volatile unsigned int *)(0x00800000u + 0x1001u);
	*up = 0xDEADBEEFu;
	chk(*up, 0xDEADBEEFu);
	chk((unsigned int)WIN8[0x1001], 0xEFu);
	chk((unsigned int)WIN8[0x1002], 0xBEu);
	chk((unsigned int)WIN8[0x1003], 0xADu);
	chk((unsigned int)WIN8[0x1004], 0xDEu);

	/* 跨字边界：0x1FFE 起 4 字节跨 0x1FFC/0x2000 两个字 */
	up = (volatile unsigned int *)(0x00800000u + 0x1FFEu);
	*up = 0x11223344u;
	chk(*up, 0x11223344u);
	chk((unsigned int)WIN8[0x1FFEu], 0x44u);
	chk((unsigned int)WIN8[0x1FFFu], 0x33u);
	chk((unsigned int)WIN8[0x2000u], 0x22u);
	chk((unsigned int)WIN8[0x2001u], 0x11u);

	/* 3. 逐字节写 -> 整字读（byte_en 组装） */
	WIN8[0x300u] = 0x11u;
	WIN8[0x301u] = 0x22u;
	WIN8[0x302u] = 0x33u;
	WIN8[0x303u] = 0x44u;
	chk(WIN32[0x300u >> 2], 0x44332211u);

	/* 4. 1KB 连续块：写一遍、读一遍 */
	t0 = TMR_COUNT;
	for (i = 0; i < 256u; i = i + 1u)
		WIN32[i] = 0xA5A50000u + i;
	t1 = TMR_COUNT;
	wr_cyc = t0 - t1;

	t0 = TMR_COUNT;
	for (i = 0; i < 256u; i = i + 1u) {
		v = WIN32[i];
		/* ⚠ 这条循环里**不调 chk()**：一次函数调用 ~190 拍，会把"吞吐"这个数
		 * 测成"调用开销"。不一致时才动计数器和首错记录。 */
		if (v != 0xA5A50000u + i) {
			fails = fails + 1u;
			if (have_first == 0u) {
				have_first = 1u;
				f_idx = 1000u + i;
				f_got = v;
				f_want = 0xA5A50000u + i;
			}
		}
	}
	t1 = TMR_COUNT;
	rd_cyc = t0 - t1;

	/* 5. 自动刷新速率：REF_PERIOD 复位默认 384 拍 */
	rd0 = CFG_REFDONE;
	t0 = TMR_COUNT;
	do {
		t1 = TMR_COUNT;
	} while ((t0 - t1) < 270000u);		/* 27MHz 下约 10 ms */
	rd1 = CFG_REFDONE;

	/* 6. 落盘（标记最后写，保证它是"跑完"的证据） */
	RES[1] = fails;
	RES[2] = f_idx;
	RES[3] = f_got;
	RES[4] = f_want;
	RES[5] = rd1 - rd0;			/* 刷新次数 */
	RES[6] = t0 - t1;			/* 拍数 */
	RES[7] = wr_cyc;
	RES[8] = rd_cyc;
	RES[9] = CFG_STATUS;
	RES[0] = 0xA5A50000u;

	/* 打到用户串口。结果块已经落盘，串口挂了也不影响主机的判定 */
	uart_puts("SD32 CPU(C): fails=");
	uart_hex(RES[1], 8);
	uart_puts(" refresh=");
	uart_hex(RES[5], 8);
	uart_puts(" cyc=");
	uart_hex(RES[6], 8);
	uart_puts(RES[1] == 0u ? "  RESULT: PASS\r\n" : "  RESULT: FAIL\r\n");

	for (;;) {
		/* 停在原地等 DM 来读；别返回（回到 bootloader 会让结果块被覆盖） */
	}
	return 0;
}
