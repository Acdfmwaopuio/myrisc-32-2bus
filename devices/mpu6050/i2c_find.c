/*=============================================================================
 * i2c_find.c -- 找出 I2C 从机到底接在**哪两根** GPIO 上（v2：改写以避开栈溢出）
 *
 *   python3 tops/dbg/dbg_host.py --port /dev/ttyUSB1 \
 *       --prog devices/mpu6050/i2c_find.c --secs 30
 *
 * 输出走用户串口（CH340，115200）。
 *
 * v1 为什么坏了（值得记下）
 * ------------------------
 *   v1 把三重循环全塞在 main 里，活跃变量多到触发**栈槽溢出**，而这个 C 后端
 *   的溢出槽寻址是错的（s0 被设成帧底，槽位偏移却是相对帧顶的负数 —— 溢出量
 *   落在已分配帧之外，一调用被调函数就被踩）。症状：IDR 恒读成 0、循环下标
 *   打印成 2048。修法两条：① 把后端修对（改动面大，未做）；② **别溢出**
 *   —— 本版把每对引脚的扫描拆成独立小函数，main 里只留两个循环变量。
 *
 * 它还避开了一个坑：**变量移位**（`x >> i`，i 是变量）走的是后端新补的
 * `shr rd, rs, rs2` 路径；虽然汇编器把它编对了，但为了少依赖一条链路，
 * 这里用"循环右移 1 位"实现取某一位。
 *
 * 干什么
 * ------
 *   1. 8 根脚全释放，逐根打印 IDR（释放时为 1 = 有外部上拉，SDA/SCL 必在其中）；
 *   2. 遍历所有有序对 (scl,sda)，各扫 0x08..0x77，打印命中的 (引脚, 地址)。
 *===========================================================================*/

#define GPIO_ODR  (*(volatile unsigned int *)(-0x800))
#define GPIO_IDR  (*(volatile unsigned int *)(-0x7FC))
#define UART_DATA (*(volatile unsigned int *)(-0xC00))
#define UART_DIV  (*(volatile unsigned int *)(-0xBFC))
#define UART_STAT (*(volatile unsigned int *)(-0xBF8))

#define DLY 8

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

/* 位掩码用**常量查表**：运行期移位/循环在有的路径上不稳，这里干脆展开。
 * （gpio_w 只有 8，8 个常量分支最稳。） */
static unsigned int mask_of(int b)
{
	if (b == 0) return 1u;
	if (b == 1) return 2u;
	if (b == 2) return 4u;
	if (b == 3) return 8u;
	if (b == 4) return 16u;
	if (b == 5) return 32u;
	if (b == 6) return 64u;
	return 128u;
}

static int get_bit(int b)
{
	unsigned int v = GPIO_IDR;
	unsigned int m = mask_of(b);
	return (v & m) != 0 ? 1 : 0;
}

static void set_bit(int b, int v)
{
	unsigned int m = mask_of(b);
	unsigned int o = GPIO_ODR;
	if (v)
		o = o | m;
	else
		o = o & ~m;
	GPIO_ODR = o;
}

static void dly(void)
{
	volatile unsigned int i;
	for (i = 0; i < DLY; i = i + 1) {
	}
}

/* ---- I2C 位级（引脚号运行期传入）---- */
static void i2c_start(int scl, int sda)
{
	set_bit(sda, 1); set_bit(scl, 1); dly();
	set_bit(sda, 0); dly();
	set_bit(scl, 0); dly();
}

static void i2c_stop(int scl, int sda)
{
	set_bit(sda, 0); dly();
	set_bit(scl, 1); dly();
	set_bit(sda, 1); dly();
}

static void wbit(int scl, int sda, int b)
{
	set_bit(sda, b); dly();
	set_bit(scl, 1); dly();
	set_bit(scl, 0); dly();
}

static int rbit(int scl, int sda)
{
	int v;
	set_bit(sda, 1); dly();
	set_bit(scl, 1); dly();
	v = get_bit(sda);
	set_bit(scl, 0); dly();
	return v;
}

static int wbyte(int scl, int sda, unsigned int b)
{
	/* 逐位展开：**这个后端的变量右移是坏的**（见 mpu6050_bb.c 同处的说明） */
	wbit(scl, sda, (int)((b >> 7) & 1u));
	wbit(scl, sda, (int)((b >> 6) & 1u));
	wbit(scl, sda, (int)((b >> 5) & 1u));
	wbit(scl, sda, (int)((b >> 4) & 1u));
	wbit(scl, sda, (int)((b >> 3) & 1u));
	wbit(scl, sda, (int)((b >> 2) & 1u));
	wbit(scl, sda, (int)((b >> 1) & 1u));
	wbit(scl, sda, (int)((b     ) & 1u));
	return rbit(scl, sda) == 0 ? 1 : 0;
}

static int probe(int scl, int sda, unsigned int a)
{
	int ok;
	i2c_start(scl, sda);
	ok = wbyte(scl, sda, (a << 1) | 0u);
	i2c_stop(scl, sda);
	return ok;
}

/* 一对引脚的整轮扫描：小函数，活跃变量只有 a / n，不溢出 */
static int scan_pair(int scl, int sda)
{
	int a, n = 0;
	GPIO_ODR = 0xFF;
	for (a = 0x08; a < 0x78; a = a + 1) {
		if (probe(scl, sda, (unsigned int)a)) {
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
		puts_("  gpio["); dec(i); puts_("] = "); dec(get_bit(i));
		puts_("\r\n");
	}
}

void main(void)
{
	int i, j, n = 0;

	UART_DIV = 233;
	GPIO_ODR = 0xFF;

	puts_("\r\n=== I2C pin finder v2 ===\r\n");
	show_idle();

	puts_("scanning all pin pairs, addr 0x08..0x77 ...\r\n");
	for (i = 0; i < 8; i = i + 1) {
		for (j = 0; j < 8; j = j + 1) {
			if (i != j)
				n = n + scan_pair(i, j);
		}
	}
	if (n == 0)
		puts_("  (no device on any pin pair)\r\n");
	puts_("done, hits = "); dec(n); puts_("\r\n");

	GPIO_ODR = 0xFF;
	for (;;) {
	}
}
