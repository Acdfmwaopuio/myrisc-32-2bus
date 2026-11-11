/*=============================================================================
 * uart.h -- 用户串口 uart_dev 的软件侧（MMIO + put/get 与几个打印助手）
 *
 *   #include "../std-uart/uart.h"
 *
 *   int main(void) {
 *       uart_init();                        // 写 DIV，按当前时钟定波特率
 *       uart_puts("hello\r\n");
 *       uart_hex(0xDEAD, 4);                // "dead"
 *       uart_dec(12345);                    // "12345"
 *   }
 *
 * 为什么有这个东西
 * ----------------
 *   这套打印代码本来在 **7 个程序里各抄了一份**（devices/sd-spi/*.c 五个、
 *   devices/mpu6050/*.c 两个）。复制粘贴的代价不是多几个字节，而是：DIV 该写
 *   多少、tx_ready 是 STAT 的第几位、`uart_dec` 到底签不签名，每份都可能写得
 *   不一样 —— 于是排查串口问题时先要怀疑"这个程序的串口驱动是不是又抄错了"。
 *   统一到这里，程序里只剩 include。
 *
 * 定位
 * ----
 *   和 `devices/soft-spi/soft_spi.h`、`devices/soft-i2c/soft_i2c.h` 同一套路：
 *   C 工具链一次只编一个源文件（cproc -> qbe -> 汇编器），所以库以 **static
 *   函数** 放在头里，#include 用。**它不是"软串口"** —— 收发在硬件里
 *   （devices/std-uart/uart_{tx,rx}_std_impl.v），这里只是寄存器包装。
 *
 * 寄存器（32 位访问；devices/std-uart/uart_dev.v，北桥设备 6）
 * ----------------------------------------------------------
 *   基址 0xFFFF_F400 —— 从 r0 偏移 -0xC00，按 addr[4:2] 译码：
 *     +0x00 DATA  [-0xC00]  写 = 入 TX FIFO（要先等 tx_ready；FIFO 满时丢弃）
 *                           读 = 从 RX FIFO 取一个
 *     +0x04 DIV   [-0xBFC]  位周期 = DIV + 1 个 clk
 *     +0x08 STAT  [-0xBF8]  [0]tx_ready(TX FIFO 未满) [1]rx_req [2]tx_busy
 *                            [3]rx_full [4]rx_empty [5]tx_empty(全部发完)
 *     +0x0C TXREM [-0xBF4]  TX FIFO 剩余可写字节数（**空=2047、满=0**）只读
 *     +0x10 RXREM [-0xBF0]  RX FIFO 剩余可接收字节数（**空=2047、满=0**）只读
 *     +0x14 FICAP [-0xBEC]  FIFO 可用容量常量 = 2047（不是 2048，见下） 只读
 *     +0x18 TXWMK [-0xBE8]  TX 中断水位：剩余可写 >= 该值时 irq_tx=1（默认 2047=排空）
 *     +0x1C RXWMK [-0xBE4]  RX 中断水位：已收字节 >= 该值时 irq_rx=1（默认 2047=收满）
 *
 *   ⚠ TXREM/RXREM 是"**还能再装几个**"，不是"已经用了多少"：
 *     已排队字节数 = UART_FIFO_CAP - UART_TXREM。容量是 2047 而不是 2048 ——
 *     11 位指针 + 2048 深存储，满判据浪费 1 格（见 devices/fifo/fifo_ctrl.v）。
 *
 *   ⚠ `tx_ready` 现在表示 **TX FIFO 未满**，不再是"串口空闲"。TX FIFO 有
 *     2047 字节缓冲：`uart_putc` 写进去就返回，连续发送时基本不用等串口发完，
 *     只有 FIFO 满（连续发了 ~2047 字节还没发走）才会卡在 `while (!tx_ready)`。
 *
 *   ⚠ **DIV 一定要写整字**（32 位）。只写低字节会让高字节留成不确定值。
 *   ⚠ 引脚是 uart1_tx = pin 73 / uart1_rx = pin 74（tops/dbg/dbg.cst），
 *     和调试口 dbg_rx/dbg_tx（pin 70/69，由 DM 自带）**完全无关**。
 *
 * 波特率（DIV 必须由软件写，这是最容易踩的一脚）
 * ---------------------------------------------
 *   uart_dev 的 DIV **复位值是 116**，那是给 13.5MHz 时钟用的。本板 27MHz
 *   晶振**直连**，所以不写 DIV 就是错的波特率 —— 现象是"满屏乱码"，
 *   而且很难想到是串口配置而不是程序逻辑。
 *
 *       位周期 = DIV + 1 个 clk
 *       13.5 MHz / 115200  ->  116
 *       27   MHz / 115200  ->  233
 *
 *   所以每个用串口的程序开头都要 `uart_init()`。想换波特率/时钟，
 *   在 #include 之前 `#define UART_DIV_DEFAULT 233` 覆盖，或者直接写
 *   `UART_DIV = 233;`。
 *
 *   ⚠ DIV 不能在收发进行到一半时改（当前这一帧的位宽会不一致）。
 *   ⚠ 收方向要求 DIV+1 足够大：uart_rx 的输入有两级同步触发器，采样点要落在
 *     位中央就得 DIV+1 >> 2。**DIV=0 只能在仿真里配合"一个时钟一位"的模型**，
 *     真机上正经链路请用 116 / 233。
 *
 * 打印助手为什么这么写
 * --------------------
 *   默认构建（alu.v:62）把乘除单元裁掉了，所以 `uart_dec` 用
 *   `(p<<3)+(p<<1)` 拼 ×10，**一条乘除都没有** —— 这里用了 `*` 就是运行期
 *   直接跑飞。改这个函数时别手滑。
 *===========================================================================*/

#ifndef MYRISC32_UART_H
#define MYRISC32_UART_H

/*----------------------------------------------------------------------------
 * 寄存器
 *--------------------------------------------------------------------------*/
#define UART_DATA (*(volatile unsigned int *)(-0xC00))	/* 0xFFFF_F400 */
#define UART_DIV  (*(volatile unsigned int *)(-0xBFC))	/* 0xFFFF_F404 */
#define UART_STAT (*(volatile unsigned int *)(-0xBF8))	/* 0xFFFF_F408 */
#define UART_TXREM (*(volatile unsigned int *)(-0xBF4))	/* 0xFFFF_F40C 只读 */
#define UART_RXREM (*(volatile unsigned int *)(-0xBF0))	/* 0xFFFF_F410 只读 */
#define UART_FICAP (*(volatile unsigned int *)(-0xBEC))	/* 0xFFFF_F414 只读 */
#define UART_TXWMK (*(volatile unsigned int *)(-0xBE8))	/* 0xFFFF_F418 TX 中断水位 */
#define UART_RXWMK (*(volatile unsigned int *)(-0xBE4))	/* 0xFFFF_F41C RX 中断水位 */

/* FIFO 可用容量。⚠ 2047 不是笔误：满判据浪费 1 格，真实可用量就是 2047，
 *   硬件侧 +0x14 FICAP 读出来的也是这个值。 */
#define UART_FIFO_CAP 2047u

/* STAT 位 */
#define UART_TX_READY 1u	/* bit0：TX FIFO 未满，可以写 DATA */
#define UART_RX_REQ   2u	/* bit1：RX FIFO 非空 */
#define UART_TX_BUSY  4u	/* bit2：正在发一帧（FIFO 里可能还有排队的） */
#define UART_RX_FULL  8u	/* bit3：RX FIFO 满 */
#define UART_RX_EMPTY 16u	/* bit4：RX FIFO 空 */
#define UART_TX_WMK 64u		/* bit6：TX 水位命中（剩余可写 >= TXWMK；默认=排空） */
#define UART_RX_WMK 128u	/* bit7：RX 水位命中（已收 >= RXWMK；默认=收满） */
#define UART_TX_EMPTY 32u	/* bit5：TX FIFO 空 **且** 发送器空闲 = 全部发完。
				   和 tx_ready 不同：发送过程中 tx_ready 仍是 1，
				   本位要等最后一个字节的停止位发完才置 1。 */

/* FIFO 剩余容量（只读）。语义：**空 = 2047、满 = 0**（"还能再装几个"）。
 * 已排队字节数 = UART_FIFO_CAP - uart_tx_remain()；
 * 已收未读字节数 = UART_FIFO_CAP - uart_rx_remain()。
 *
 * ⚠ 与 STAT 的 `tx_ready` 不重复：tx_ready 只回答"有没有空间"（1 位），
 *   这两个给出**具体还能装多少** —— 做批量发送的流控窗口（例如一次 DMA 灌
 *   多少字节不被丢弃）时用它们，别用 `while (!tx_ready)` 一个字节一个字节试。 */
static unsigned int uart_tx_remain(void)
{
	return UART_TXREM & 0x7FFu;
}

static unsigned int uart_rx_remain(void)
{
	return UART_RXREM & 0x7FFu;
}

/* 本板 27MHz 直连下的 115200。换时钟/波特率就覆盖它。 */
#ifndef UART_DIV_DEFAULT
#define UART_DIV_DEFAULT 233u
#endif

/*----------------------------------------------------------------------------
 * 配置
 *--------------------------------------------------------------------------*/

/* ⚠⚠ **板上比特流没带 `-D USE_USART` 时，整个 uart_dev 不在设计里**（见
 *   tops/dbg/Makefile 的 extra_flags）。那时候这些寄存器落到北桥的未译码空洞
 *   —— 读回恒 0、写进去没人收。后果不是"打不出字"，而是 `uart_putc` 的
 *   `while (!tx_ready)` **永远出不来**：程序在第一条打印上就死住，现象是
 *   "LED 不闪、什么也没有"。
 *   这种板上跑任何带串口的程序，都要 `#define UART_NO_TX 1` 编译（下面的
 *   TX 侧会变成空操作），诊断改从 RAM 里的全局变量读（boot/bootloader.c 的
 *   `sd_t_cmd0_r1`、`fs_vol` 那几个追踪量就是为这个留的）。 */

#ifndef UART_NO_TX

/* 写 DIV。**每个用串口的程序都要调**（复位值 116 是按 13.5MHz 算的）。 */
static void uart_init(void)
{
	UART_DIV = UART_DIV_DEFAULT;
}

/* 运行期改波特率。⚠ 只在空闲时改。 */
static void uart_set_div(unsigned int div)
{
	UART_DIV = div;
}

/*----------------------------------------------------------------------------
 * 发送
 *--------------------------------------------------------------------------*/

/* 发一个字节：先等 TX FIFO 有空间（tx_ready），再写 DATA 入队。
 * FIFO 有 2047 字节缓冲，所以只有连续发很多字节（或 DMA 猛灌）时才会真的
 * 等到串口把前面的发完。
 * \n 不会自动变 \r\n —— 串口终端要 \r\n 就自己发。 */
static void uart_putc(int c)
{
	while ((UART_STAT & UART_TX_READY) == 0) {
	}
	UART_DATA = (unsigned int)(c & 0xFF);
}

static void uart_puts(const char *s)
{
	while (*s)
		uart_putc((int)*s++);
}

/* 半字节（0-f），小写 */
static void uart_hex4(unsigned int d)
{
	d = d & 0xFu;
	if (d < 10u) uart_putc('0' + (int)d);
	else         uart_putc('a' + (int)d - 10);
}

/* 定宽十六进制，digits 个半字节（不足补前导 0）。uart_hex(0xDEAD, 4) = "dead" */
static void uart_hex(unsigned int v, int digits)
{
	int i;
	for (i = (digits << 2) - 4; i >= 0; i = i - 4)
		uart_hex4((v >> i) & 0xFu);
}

/* 无符号十进制。
 *
 * 先把 10 的各次幂压进栈数组（用移位加，见文件头"为什么这么写"），
 * 再逐位减 —— 反过来逐位取模需要除法，会被裁掉。 */
static void uart_dec(unsigned int u)
{
	unsigned int pw[10];
	int np = 0;
	unsigned int p = 1, hi;
	int d;

	while (1) {
		pw[np++] = p;
		hi = (p << 3) + (p << 1);	/* p * 10，不用乘法 */
		if (hi > u || hi < p || np >= 10)
			break;
		p = hi;
	}
	while (np) {
		p = pw[--np];
		d = 0;
		while (u >= p) {
			u = u - p;
			d = d + 1;
		}
		uart_putc('0' + d);
	}
}

static void uart_dec_signed(int v)
{
	if (v < 0) {
		uart_putc('-');
		uart_dec(~(unsigned int)v + 1u);	/* 取反加一 = 取绝对值 */
	} else {
		uart_dec((unsigned int)v);
	}
}

/* `xx xx xx ...`（小写、空格分隔），排查"读回来的是什么"时最常用的一行。 */
static void uart_hexbuf(const unsigned char *p, int n)
{
	int i;
	for (i = 0; i < n; i = i + 1) {
		uart_hex((unsigned int)p[i], 2);
		if (i + 1 < n)
			uart_putc(' ');
	}
}

#else /* UART_NO_TX：TX 侧全部空操作，见上面的说明 */

static void uart_init(void) { }
static void uart_set_div(unsigned int div) { }
static void uart_putc(int c) { }
static void uart_puts(const char *s) { }
static void uart_hex4(unsigned int d) { }
static void uart_hex(unsigned int v, int digits) { }
static void uart_dec(unsigned int u) { }
static void uart_dec_signed(int v) { }
static void uart_hexbuf(const unsigned char *p, int n) { }

#endif /* UART_NO_TX */

/*----------------------------------------------------------------------------
 * 接收
 *
 * ⚠ 定义 UART_NO_RX 可以整块去掉。头文件里的 static 函数**没有死代码消除**
 *   （cproc 会把没调用到的也发出来），bootloader 这种只要"能打串口"的程序
 *   就得靠这个开关省掉几百字节 —— 它在 16KB 的 block0 里，见 boot/mkboot.sh。
 *--------------------------------------------------------------------------*/
#ifndef UART_NO_RX

/* FIFO 里有数据吗 */
static int uart_rx_ready(void)
{
	return (UART_STAT & UART_RX_REQ) != 0;
}

/* 取一个字节；**没有数据返回 -1**（不阻塞）。 */
static int uart_getc(void)
{
	if ((UART_STAT & UART_RX_REQ) != 0)
		return (int)(UART_DATA & 0xFFu);
	return -1;
}

/* 阻塞取一个字节（0..255）。FIFO 空就一直等。 */
static int uart_getc_wait(void)
{
	int c;
	while ((c = uart_getc()) < 0) {
	}
	return c;
}

#endif /* UART_NO_RX */

#endif /* MYRISC32_UART_H */
