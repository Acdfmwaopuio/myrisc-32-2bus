/*=============================================================================
 * mpu6050_bb.c -- 软件位翻转 I2C 驱动 MPU6050（用户串口交互）
 *
 *   python3 tops/dbg/dbg_host.py --port /dev/ttyUSB1 \
 *       --prog devices/mpu6050/mpu6050_bb.c --secs 60
 *
 *   然后拿用户串口（CH340 -> /dev/ttyUSB2）115200 8N1 交互：
 *     i  WHO_AM_I       w  唤醒     a  读加速度/温度/陀螺
 *     s  扫总线         x  软复位   h/?  帮助
 *   详见文件末尾的帮助文本。
 *
 * 为什么在 CPU 上翻转，而不是主机经 DM 翻
 * ----------------------------------------
 *   DM 可以 LB/SB 0xFFFF_F800 直接驱 GPIO（tops/dbg/i2c_probe.py 就是那么干的，
 *   不用写程序、不用综合就能扫总线）。但主机每笔 LB/SB 是"串口一整帧"
 *   （115200 下约 1.4ms），一次位翻转要好几笔 -> SCL 只有百 Hz 量级。
 *   实测那种速度下 MPU6050 **不 ACK**（两种 SDA/SCL 分配都试过），
 *   而 GPIO 的驱动/回读本身是对的 —— 所以问题在速率，不在电气。
 *   => 位翻转必须在 CPU 上做：一条指令约 10 拍（微码取指公操作开销大），
 *      27MHz 下轻松做到几十~几百 kHz。
 *
 * 硬件路径（为什么是这两根脚）
 * ----------------------------
 *   CPU sw 0xFFFF_F800 (ODR) -> gpio_reg.odr -> 三态门 -> 引脚
 *   CPU lw 0xFFFF_F804 (IDR) <- 两级同步后的引脚真实电平
 *   tops/dbg/dbg.cst: gpio[2]=pin49(SDA)  gpio[3]=pin55(SCL)（用户指定接线）
 *
 *   ⚠ 8 根 gpio 在 .cst 里都是 PULL_MODE=NONE —— **板上没有内部上拉**。
 *     I2C 靠从机模块自带的 4.7k 上拉（实测挂上 MPU6050 后 pin49/pin55
 *     释放时 IDR 都读到 1）。换没有上拉的从机板就得自己外接两个电阻。
 *
 * 准双向口的开漏语义
 * ------------------
 *   写 0 = 强拉低；写 1 = 释放（高阻），由外部上拉拉高。
 *   所以"发 1"和"读"都要先 release（写 1），这是 I2C 位翻转的关键。
 *   IDR 是**两级同步**后的值，所以读完立刻用没问题（同步延迟 2 拍 << 位周期）。
 *
 * 时序
 * ----
 *   一个位 = SDA 建立 -> SCL 拉高（从机在此采样）-> SCL 拉低。
 *   每个半周期由 I2C_DLY 个空转循环拖住。按仓库实测（tops/dbg/prog/
 *   led_flow_c.c 文件头）：微码约 9.5 拍/指令，一个最简单的循环约几十拍/圈。
 *   I2C_DLY 取小值即可 —— **I2C 没有最低时钟频率**，宁可慢也别超 400kHz。
 *   实测本程序在板上能正常读写 MPU6050（见 2026-10-03 的板上记录）。
 *
 * 结果块（给主机 DM 侧核对，不依赖用户串口）
 * ------------------------------------------
 *   0x3000 起 8 个字（⚠ 必须在**程序映像之外**：早期放在 0x0F00，
 *   而映像有 ~5.7K，结果块写下去正好盖住自己的代码/字符串；
 *   栈从 0x4000 向下长、用量 <200 字节，所以 0x3000 是安全的空洞）：
 *     +0x00 WHO_AM_I(0x75) 读回值      +0x04 该次读的 ACK 状态(1=成功)
 *     +0x08 ACCEL_X                     +0x0C ACCEL_Y
 *     +0x10 ACCEL_Z                     +0x14 TEMP(原始)
 *     +0x18 GYRO_X                      +0x1C 状态字（见下面 ST_*）
 *   主机 HALT 之后 LB 这一段就能判"板上真的读到了 0x68"。
 *
 * ⚠ 编译链的坑（见 doc/abi.md、test-instr/autotest/run_dma_c.sh）
 *   * 默认构建把乘除单元裁掉了（alu.v 的 ifdef USE_MULDIV）——本程序
 *     **一个 `*` `/` `%` 都没有**：hex 打印走"常量移位 + 展开"，数组下标
 *     全是 `unsigned char`（步长 1，不需要乘 4）。
 *   * **绝不要用变量右移**（`x >> i`，i 是变量）：这个 C 后端把寄存器移位量
 *     编成左移（ISA 移向由 rs2[5] 决定，R 型 `shr` 实际不右移）。本程序最早
 *     就是在 `i2c_wbyte` 里用 `(b>>i)&1` 逐位发地址，地址高 7 位全发成 0，
 *     害得"任何从机都不 ACK"，查了很久接线和供电。凡移位一律用常量展开。
 *   * 栈顶由 crt0 决定（MYRISC32_CRT0），dbg_host.compile_c 会显式传。
 *===========================================================================*/

/* ---- MMIO（r0 相对偏移；0xFFFF_F800 = -0x800）---- */
#define GPIO_ODR  (*(volatile unsigned int *)(-0x800))
#define GPIO_IDR  (*(volatile unsigned int *)(-0x7FC))
#define UART_DATA (*(volatile unsigned int *)(-0xC00))
#define UART_DIV  (*(volatile unsigned int *)(-0xBFC))
#define UART_STAT (*(volatile unsigned int *)(-0xBF8))

/* ---- 结果块（block0 里，镜像之外）---- */
#define RES ((volatile unsigned int *)0x3000)

/* 校准数据。**用固定 RAM 地址而不是全局变量**：这个 C 后端对"具名全局变量
 * 的直接 load/store"会发汇编器不认的 `<sym>, t0`（见 emit.c 的说明），而指向
 * 绝对地址的指针没这个问题（RES 一直是这么用的）。
 *   +0x00..0x08  gyro 零偏（LSB，三轴）
 *   +0x0C..0x14  accel 失调（LSB，校准时按平放 (0,0,16384) 算）
 *   +0x18        有效标志 0xCA1 */
#define CAL ((volatile int *)0x3040)
#define CAL_MAGIC 0xCA1
#define CAL_N 128			/* 采样次数（2 的幂方便，但这里用减法除法不依赖它） */

/* ---- 引脚 ---- */
#define SDA_BIT 2			/* gpio[2] = pin 49 */
#define SCL_BIT 3			/* gpio[3] = pin 55 */

/* ---- 从机 ---- */
#define MPU_ADDR 0x68			/* AD0 接地；接高就是 0x69 */

/* 位周期旋钮：每个半周期空转 I2C_DLY 圈。改大就慢。 */
#ifndef I2C_DLY
#define I2C_DLY 8
#endif

/* MPU6050 寄存器 */
#define R_SMPLRT_DIV   0x19
#define R_CONFIG       0x1A
#define R_GYRO_CONFIG  0x1B
#define R_ACCEL_CONFIG 0x1C
#define R_ACCEL_XOUT_H 0x3B
#define R_PWR_MGMT_1   0x6B
#define R_WHO_AM_I     0x75

/* 结果块下标 */
#define I_WHO    0
#define I_WHOOK  1
#define I_AX     2
#define I_AY     3
#define I_AZ     4
#define I_TEMP   5
#define I_GX     6
#define I_STAT   7

/* 状态位 */
#define ST_WHOAMI_OK 1
#define ST_WOKE      2
#define ST_SENSOR_OK 4
#define ST_CAL       8

/*========================================================================
 * GPIO 位操作（准双向：写 0 拉低 / 写 1 释放）
 *
 * ⚠ 这里**故意不设软件影子变量**（以前有个 `static unsigned int odr_shadow`）：
 *   qbe 的 myrisc32 后端对"具名全局变量的直接 load/store"会发一条
 *   `<符号>, t0` 的伪指令（emit.c 的 emitaddr + ", t0"），而本仓库的汇编器
 *   不认这种写法（报 "未知指令 'odr_shadow'"）。dma_e2e.c 之所以没事，是因为
 *   它全用**指向绝对地址的局部指针**，走的是寄存器间接那条路。
 *   直接回读 ODR 既避开了这个坑，也少一份可能与硬件不同步的影子状态
 *   （gpio_reg 的 ODR 是可回读的，见 devices/gpio_reg.v 的 R_ODR 分支）。
 *   代价是每位多一次 MMIO 读 —— I2C 没有最低时钟频率，慢一点无所谓。
 *========================================================================*/
static void sda_set(int v)
{
	unsigned int o = GPIO_ODR;
	if (v)
		o = o | (1u << SDA_BIT);
	else
		o = o & ~(1u << SDA_BIT);
	GPIO_ODR = o;
}

static void scl_set(int v)
{
	unsigned int o = GPIO_ODR;
	if (v)
		o = o | (1u << SCL_BIT);
	else
		o = o & ~(1u << SCL_BIT);
	GPIO_ODR = o;
}

static int sda_get(void)
{
	return (int)((GPIO_IDR >> SDA_BIT) & 1u);
}

static void i2c_dly(void)
{
	volatile unsigned int i;
	for (i = 0; i < I2C_DLY; i = i + 1) {
	}
}

/*========================================================================
 * I2C 位级
 *========================================================================*/
static void i2c_start(void)
{
	sda_set(1);
	scl_set(1);
	i2c_dly();
	sda_set(0);			/* SCL 高时 SDA 下降 = START */
	i2c_dly();
	scl_set(0);
	i2c_dly();
}

static void i2c_stop(void)
{
	sda_set(0);
	i2c_dly();
	scl_set(1);
	i2c_dly();
	sda_set(1);			/* SCL 高时 SDA 上升 = STOP */
	i2c_dly();
}

static void i2c_wbit(int b)
{
	sda_set(b);			/* SCL 低时改 SDA */
	i2c_dly();
	scl_set(1);			/* 从机在这个上升沿采样 */
	i2c_dly();
	scl_set(0);
	i2c_dly();
}

static int i2c_rbit(void)
{
	int v;
	sda_set(1);			/* 释放，交给从机驱 */
	i2c_dly();
	scl_set(1);
	i2c_dly();
	v = sda_get();			/* 位中央采样 */
	scl_set(0);
	i2c_dly();
	return v;
}

/* 返回 1 = 从机 ACK
 *
 * ⚠ **逐位展开，不用变量右移**。这个 C 后端把"寄存器移位量"编成了左移
 *   （ISA 的移向由 rs2[5] 决定，R 型 `shr` 实际不右移 —— 见
 *   tools/cproc-qbe-cc/qbe-1.2/myrisc32/emit.c 里 Oshr 那段注释）。
 *   原来这里是 `for(i=7;i>=0;i--) i2c_wbit((b>>i)&1)`，于是**地址字节的高
 *   7 位全被发成 0**，任何从机都不会 ACK —— 现象是"时序看着都对、就是没人
 *   应答"，极难查。以后这个后端里凡是要移位，都用立即数/常量展开。 */
static int i2c_wbyte(unsigned int b)
{
	i2c_wbit((int)((b >> 7) & 1u));
	i2c_wbit((int)((b >> 6) & 1u));
	i2c_wbit((int)((b >> 5) & 1u));
	i2c_wbit((int)((b >> 4) & 1u));
	i2c_wbit((int)((b >> 3) & 1u));
	i2c_wbit((int)((b >> 2) & 1u));
	i2c_wbit((int)((b >> 1) & 1u));
	i2c_wbit((int)((b     ) & 1u));
	return i2c_rbit() == 0 ? 1 : 0;
}

/* ack=1 表示还要继续读（主发 ACK），0 = 最后一个字节（主发 NACK） */
static unsigned int i2c_rbyte(int ack)
{
	unsigned int v = 0;
	int i;
	for (i = 0; i < 8; i = i + 1)
		v = (v << 1) | (unsigned int)i2c_rbit();
	i2c_wbit(ack ? 0 : 1);
	return v;
}

/* 总线恢复：上电 / CPU 复位时，从机很可能正卡在**半个事务**里（SDA 被它
 * 拽着），这时直接发 START 是无效的 —— 现象就是"启动第一次读必然失败，
 * 之后手敲 'i' 又好了"（实测如此）。标准做法：SDA 放开，打 9 个 SCL 脉冲
 * 把残余位顶出去，再补一个 STOP。 */
static void i2c_recover(void)
{
	int i;
	volatile unsigned int d;

	sda_set(1);
	scl_set(1);
	for (d = 0; d < 20000; d++) {	/* 也顺手等一等上电/复位后的稳定 */
	}
	for (i = 0; i < 9; i = i + 1) {
		scl_set(0);
		i2c_dly();
		scl_set(1);
		i2c_dly();
	}
	sda_set(0);			/* SCL 高时 SDA 低->高 = STOP */
	i2c_dly();
	scl_set(1);
	i2c_dly();
	sda_set(1);
	i2c_dly();
}

/*========================================================================
 * MPU6050 事务
 *========================================================================*/
static int mpu_write(unsigned char reg, unsigned char val)
{
	int ok;
	i2c_start();
	ok = i2c_wbyte(((unsigned int)MPU_ADDR << 1) | 0u);
	if (ok)
		ok = i2c_wbyte(reg);
	if (ok)
		ok = i2c_wbyte(val);
	i2c_stop();
	return ok;
}

/* 返回 1 = 整笔成功（地址/寄存器都 ACK 过） */
static int mpu_read(unsigned char reg, unsigned char *buf, int n)
{
	int ok, i;
	i2c_start();
	ok = i2c_wbyte(((unsigned int)MPU_ADDR << 1) | 0u);
	if (ok)
		ok = i2c_wbyte(reg);
	if (ok) {
		i2c_start();		/* repeated start */
		ok = i2c_wbyte(((unsigned int)MPU_ADDR << 1) | 1u);
	}
	if (ok) {
		for (i = 0; i < n; i = i + 1)
			buf[i] = (unsigned char)i2c_rbyte(i != n - 1);
	}
	i2c_stop();
	return ok;
}

static int i2c_probe(unsigned char a)
{
	int ok;
	i2c_start();
	ok = i2c_wbyte(((unsigned int)a << 1) | 0u);
	i2c_stop();
	return ok;
}

/*========================================================================
 * 用户串口（uart_dev @0xFFFF_F400）
 *========================================================================*/
static void uart_putc(int c)
{
	while ((UART_STAT & 1u) == 0) {	/* 等 tx_ready */
	}
	UART_DATA = (unsigned int)(c & 0xFF);
}

static void uart_puts(char *s)
{
	while (*s)
		uart_putc((int)*s++);
}

/* 十六进制打印。**不用乘法，也不用变量右移**：
 *   * 乘除单元在默认构建里被裁掉（alu.v 的 ifdef USE_MULDIV）；
 *   * 变量的右移在这个后端是坏的（见 emit.c 里 Oshr 的注释），
 *     所以这里全部写成**常量移位** + 展开。 */
static void uart_puthex4(int d)
{
	if (d < 10)
		uart_putc('0' + d);
	else
		uart_putc('a' + d - 10);
}

static void uart_hex(unsigned int v, int digits)
{
	if (digits >= 8) uart_puthex4((int)((v >> 28) & 0xFu));
	if (digits >= 7) uart_puthex4((int)((v >> 24) & 0xFu));
	if (digits >= 6) uart_puthex4((int)((v >> 20) & 0xFu));
	if (digits >= 5) uart_puthex4((int)((v >> 16) & 0xFu));
	if (digits >= 4) uart_puthex4((int)((v >> 12) & 0xFu));
	if (digits >= 3) uart_puthex4((int)((v >>  8) & 0xFu));
	if (digits >= 2) uart_puthex4((int)((v >>  4) & 0xFu));
	uart_puthex4((int)(v & 0xFu));
}

/* 十进制打印。**不用 `/` `%`**：默认构建把乘除单元裁掉了（alu.v
 * 的 ifdef USE_MULDIV），所以这里用"10 的幂表 + 反复减"来做。
 * p*10 写成 (p<<3)+(p<<1)，全程只有移位和加减。 */
static void uart_dec(int v)
{
	unsigned int pw[10];
	int np = 0;
	unsigned int p = 1, u, hi;
	int neg = 0, d;

	if (v < 0) {
		neg = 1;
		u = ~(unsigned int)v + 1u;	/* 取绝对值，避开 INT_MIN 的溢出 */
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
		uart_putc('-');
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

/* 读一个字节；-1 = 没有数据 */
static int uart_getc(void)
{
	if ((UART_STAT & 2u) != 0)
		return (int)(UART_DATA & 0xFFu);
	return -1;
}

/*========================================================================
 * MPU6050 操作
 *========================================================================*/
static int whoami(unsigned char *who)
{
	return mpu_read(R_WHO_AM_I, who, 1);
}

static int wake(void)
{
	/* PWR_MGMT_1 bit6 = SLEEP。写 0 唤醒；顺手清掉 TEMP_DIS 之外的位 */
	return mpu_write(R_PWR_MGMT_1, 0x00);
}

static int read_sensors(unsigned char *b)
{
	/* 0x3B..0x48：ACCEL(6) TEMP(2) GYRO(6) = 14 字节，一次连读 */
	return mpu_read(R_ACCEL_XOUT_H, b, 14);
}

static int be16(unsigned char hi, unsigned char lo)
{
	int v = ((int)hi << 8) | (int)lo;
	if (v & 0x8000)
		v = v - 0x10000;
	return v;
}

/*========================================================================
 * 标定换算：全程只用移位 / 加减 / "减法除法"
 *
 *   * 默认构建把乘除单元裁掉了（alu.v 的 ifdef USE_MULDIV），所以一个 `*`
 *     `/` `%` 都不能用；
 *   * 变量的右移在这个后端也不可靠（见 emit.c 里 Oshr 的注释），所以这里
 *     一次 `>>`（非常量）都没有。
 *   被除数最大约 3.3e7、除数都是固定常量，最多几千次减法，27MHz 下仍是
 *   毫秒级，完全不值得为它上除法器。
 *========================================================================*/

/* 有符号除法 v / n（n > 0），用反复减法 */
static int div_r(int v, int n)
{
	int q = 0, neg = 0;
	if (v < 0) {
		neg = 1;
		v = 0 - v;
	}
	while (v >= n) {
		v = v - n;
		q = q + 1;
	}
	return neg ? (0 - q) : q;
}

static int mul10(int v)
{
	return (v << 3) + (v << 1);
}

static int mul1000(int v)
{
	return (v << 10) - (v << 4) - (v << 3);
}

/* 打印一个"十分之一"为单位的带符号数，形如 -1.6 */
static void uart_tenths(int d)
{
	int q, r, neg = 0;
	if (d < 0) {
		neg = 1;
		d = 0 - d;
	}
	q = div_r(d, 10);
	r = d - mul10(q);
	if (neg)
		uart_putc('-');
	uart_dec(q);
	uart_putc('.');
	uart_dec(r);
}

/* 陀螺 LSB -> °/s（默认 ±250°/s 档，131 LSB/(°/s)） */
static void uart_dps(int lsb)
{
	uart_tenths(div_r(mul10(lsb), 131));
}

/* 加速度 LSB -> mg（默认 ±2g 档，16384 LSB/g） */
static void uart_mg(int lsb)
{
	uart_dec(div_r(mul1000(lsb), 16384));
}

/* 温度 raw -> °C（T = raw/340 + 36.53），打成一位小数 */
static void uart_temp(int raw)
{
	uart_tenths(div_r(mul10(raw), 340) + 365);
}

/* 静止校准：陀螺仪求零偏，加速度计按"平放"求失调。1 = 成功。
 *
 * ⚠ 校准时必须**静止 + 水平**：加速度计那三项是按"此刻重力是 (0,0,+1g)"
 *   推出来的。倾斜着校准，失调里就会混进姿态，之后算出来的倾角全错。
 *   陀螺仪零偏则与姿态无关，只是会随温度漂，所以正经用法是**每次上电校一次**。 */
static int calibrate(void)
{
	int i, k;
	int gx = 0, gy = 0, gz = 0, ax = 0, ay = 0, az = 0;
	unsigned char b[14];

	uart_puts("calibrating ");
	uart_dec(CAL_N);
	uart_puts(" samples -- keep the board STILL and LEVEL...\r\n");

	for (i = 0; i < CAL_N; i = i + 1) {
		if (!read_sensors(b)) {
			uart_puts("read failed (no ACK)\r\n");
			return 0;
		}
		ax = ax + be16(b[0], b[1]);
		ay = ay + be16(b[2], b[3]);
		az = az + be16(b[4], b[5]);
		gx = gx + be16(b[8], b[9]);
		gy = gy + be16(b[10], b[11]);
		gz = gz + be16(b[12], b[13]);
		for (k = 0; k < 2000; k = k + 1) {	/* 隔开约 1ms，别重复读同一帧 */
		}
	}

	CAL[0] = div_r(gx, CAL_N);
	CAL[1] = div_r(gy, CAL_N);
	CAL[2] = div_r(gz, CAL_N);
	CAL[3] = div_r(ax, CAL_N);
	CAL[4] = div_r(ay, CAL_N);
	CAL[5] = div_r(az, CAL_N) - 16384;	/* 校准时重力应在 +Z */
	CAL[6] = CAL_MAGIC;

	uart_puts("gyro bias: ");
	uart_dps(CAL[0]);
	uart_puts(" ");
	uart_dps(CAL[1]);
	uart_puts(" ");
	uart_dps(CAL[2]);
	uart_puts(" dps\r\naccel off: ");
	uart_dec(CAL[3]);
	uart_puts(" ");
	uart_dec(CAL[4]);
	uart_puts(" ");
	uart_dec(CAL[5]);
	uart_puts(" LSB\r\n('a' now also prints corrected acc mg / gyr dps)\r\n");
	return 1;
}

/* 把 14 字节原始值填进结果块并打印 */
static void report_sensors(unsigned char *b)
{
	int ax = be16(b[0], b[1]);
	int ay = be16(b[2], b[3]);
	int az = be16(b[4], b[5]);
	int tp = be16(b[6], b[7]);
	int gx = be16(b[8], b[9]);
	int gy = be16(b[10], b[11]);
	int gz = be16(b[12], b[13]);

	RES[I_AX] = (unsigned int)ax;
	RES[I_AY] = (unsigned int)ay;
	RES[I_AZ] = (unsigned int)az;
	RES[I_TEMP] = (unsigned int)tp;
	RES[I_GX] = (unsigned int)gx;

	uart_puts("ACCEL  x=");
	uart_dec(ax);
	uart_puts(" y=");
	uart_dec(ay);
	uart_puts(" z=");
	uart_dec(az);
	uart_puts("\r\n");

	uart_puts("TEMP   raw=");
	uart_dec(tp);
	uart_puts(" (");
	uart_temp(tp);
	uart_puts(" C)\r\n");
	uart_puts("GYRO   x=");
	uart_dec(gx);
	uart_puts(" y=");
	uart_dec(gy);
	uart_puts(" z=");
	uart_dec(gz);
	uart_puts("\r\n");

	/* 校准过的话再打一行有物理意义的：加速度 mg、角速度 °/s */
	if (CAL[6] == CAL_MAGIC) {
		uart_puts("CAL    acc ");
		uart_mg(ax - CAL[3]);
		uart_puts(" ");
		uart_mg(ay - CAL[4]);
		uart_puts(" ");
		uart_mg(az - CAL[5]);
		uart_puts(" mg   gyr ");
		uart_dps(gx - CAL[0]);
		uart_puts(" ");
		uart_dps(gy - CAL[1]);
		uart_puts(" ");
		uart_dps(gz - CAL[2]);
		uart_puts(" dps\r\n");
	}
}

/*========================================================================
 * main
 *========================================================================*/
void main(void)
{
	unsigned char who = 0, b[14];
	unsigned int stat = 0;
	int c, i;

	/* 波特率：27MHz / 115200 - 1 = 233（必须写**字**，别只写低字节） */
	UART_DIV = 233;

	GPIO_ODR = 0xFF;		/* 8 根脚全部释放（空闲：SDA/SCL 都被上拉为高） */

	/* 先把可能卡在半事务里的从机拉出来，再开始 */
	i2c_recover();

	/* ---- 上电自检：读 WHO_AM_I ---- */
	if (whoami(&who)) {
		stat |= ST_WHOAMI_OK;
		RES[I_WHOOK] = 1;
	}
	RES[I_WHO] = who;

	uart_puts("\r\n=== myrisc32 MPU6050 bit-bang I2C ===");
	uart_puts("\r\nSDA=gpio[2]/pin49  SCL=gpio[3]/pin55  addr=0x68\r\n");
	if (stat & ST_WHOAMI_OK) {
		uart_puts("WHO_AM_I(0x75) = 0x");
		uart_hex(who, 2);
		if (who == 0x68)
			uart_puts("  OK (MPU6050)\r\n");
		else
			uart_puts("  (注意：不是 0x68)\r\n");
	} else {
		uart_puts("WHO_AM_I 读**失败**（无 ACK）——查：VCC/GND、"
			  "SDA/SCL 有没有接反、上拉电阻\r\n");
	}

	/* 上电自检顺手唤醒并读一次传感器 */
	if (stat & ST_WHOAMI_OK) {
		if (wake())
			stat |= ST_WOKE;
		for (i = 0; i < 20000; i++) {	/* 等第一帧（约 1/8s） */
		}
		if (read_sensors(b)) {
			stat |= ST_SENSOR_OK;
			report_sensors(b);
		} else {
			uart_puts("读 0x3B 失败\r\n");
		}
	}
	RES[I_STAT] = stat;
	uart_puts("type 'h' for help\r\n");

	/* ---- 交互循环 ---- */
	for (;;) {
		c = uart_getc();
		if (c < 0)
			continue;

		if (c == 'h' || c == '?' || c == '\r' || c == '\n') {
			uart_puts("\r\ncommands:\r\n"
				  "  i  read WHO_AM_I (0x75)\r\n"
				  "  w  wake (PWR_MGMT_1=0)\r\n"
				  "  a  read accel/temp/gyro (0x3B..0x48)\r\n"
				  "  c  calibrate gyro bias / accel offset (keep STILL + LEVEL)\r\n"
				  "  s  scan I2C bus\r\n"
				  "  x  soft reset (PWR_MGMT_1=0x80)\r\n"
				  "  p  print GPIO ODR/IDR (接线自检)\r\n"
				  "  h  this help\r\n");
		} else if (c == 'i') {
			if (whoami(&who)) {
				RES[I_WHO] = who;
				uart_puts("WHO_AM_I = 0x");
				uart_hex(who, 2);
				uart_puts(who == 0x68 ? "  OK\r\n" : "  ?\r\n");
			} else {
				uart_puts("WHO_AM_I: no ACK\r\n");
			}
		} else if (c == 'w') {
			if (wake()) {
				RES[I_STAT] = RES[I_STAT] | (unsigned int)ST_WOKE;
				uart_puts("woke (PWR_MGMT_1 <- 0)\r\n");
			} else {
				uart_puts("wake: no ACK\r\n");
			}
		} else if (c == 'a') {
			if (read_sensors(b)) {
				RES[I_STAT] = RES[I_STAT] | (unsigned int)ST_SENSOR_OK;
				report_sensors(b);
			} else {
				uart_puts("read 0x3B: no ACK\r\n");
			}
		} else if (c == 'c') {
			if (calibrate())
				RES[I_STAT] = RES[I_STAT] | (unsigned int)ST_CAL;
		} else if (c == 'x') {
			if (mpu_write(R_PWR_MGMT_1, 0x80))
				uart_puts("soft reset sent\r\n");
			else
				uart_puts("soft reset: no ACK\r\n");
		} else if (c == 'p') {
			/* 接线自检：SCL/SDA 都释放时 IDR 该是 1（外部上拉）；
			 * 单独拉低一根，另一根不受影响（不短路）。 */
			uart_puts("ODR=0x");
			uart_hex(GPIO_ODR, 2);
			uart_puts("  IDR=0x");
			uart_hex(GPIO_IDR, 2);
			uart_puts("\r\n");
		} else if (c == 's') {
			int n = 0;
			uart_puts("scan:");
			for (i = 0x08; i < 0x78; i = i + 1) {
				if (i2c_probe((unsigned char)i)) {
					uart_puts(" 0x");
					uart_hex((unsigned int)i, 2);
					n = n + 1;
				}
			}
			if (n == 0)
				uart_puts(" (none)");
			uart_puts("\r\n");
		} else {
			uart_puts("? (type h)\r\n");
		}
	}
}
