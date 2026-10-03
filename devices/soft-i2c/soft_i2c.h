/*=============================================================================
 * soft_i2c.h -- 软件位翻转 I2C 主机（GPIO 准双向口 / 开漏）
 *
 *   #define SI2C_SCL_BIT  3
 *   #define SI2C_SDA_BIT  2
 *   #include "soft_i2c.h"
 *
 * 定位
 * ----
 *   一个不依赖任何硬件 I2C 外设的 **bit-bang 主机**：CPU 直接翻 GPIO 的
 *   ODR/IDR，按 I2C 时序把字节一位一位送出去/收回来。仓库里第一份用户是
 *   `devices/mpu6050/mpu6050_bb.c`。
 *
 *   为什么用"头文件库"而不是 .c + .h：本仓库的 C 工具链一次只编一个源文件
 *   （cproc -> qbe -> 汇编器，见 tops/dbg/dbg_host.py 的 compile_c），所以库
 *   以 **static 函数**的形式放在头里，#include 进来即可；不会有重复符号问题。
 *
 * 电气前提（很重要）
 * ------------------
 *   I2C 是**开漏**总线：器件只会把线拉低，高电平靠上拉电阻。
 *   本 SoC 的 GPIO 正好是准双向口（devices/gpio_reg.v）：
 *       写 0 = 强拉低；写 1 = 释放（高阻，交给外部上拉）
 *   所以"发 1"和"读"都要先释放（写 1）—— 这正是开漏的语义，天然合拍。
 *
 *   ⚠ 板上 8 根 gpio 在本板 .cst 里全是 PULL_MODE=NONE（**没有内部上拉**），
 *     上拉必须来自从机模块自带或外接电阻，否则两根线都拉不上去。
 *     上电/复位后可以调用 si2c_lines_ok() 先确认空闲电平是高。
 *
 * 时钟
 * ----
 *   I2C **没有最低时钟频率**，所以这里不需要精确分频：每个半周期空转
 *   SI2C_DLY 圈就够了。宁可慢也别超 400kHz（快速模式上限）。
 *   ⚠ 本 SoC 是微码 CPU，一条指令约 10 拍（见 doc/abi.md），所以 DLY 给个
 *     小值（默认 8）就已经是几十~一两百 kHz 量级。
 *
 * 配置（在 #include 之前 #define，都有默认值）
 * ------------------------------------------
 *   SI2C_GPIO_ODR / SI2C_GPIO_IDR   GPIO 的两个寄存器（默认 0xFFFF_F800/F804）
 *   SI2C_SCL_BIT / SI2C_SDA_BIT     初始位号（默认 3 / 2）
 *   SI2C_DLY                        半周期空转圈数（默认 8）
 *
 *   位号也可以在运行期用 si2c_config() 改 —— 排查接线（遍历引脚对）就靠它。
 *
 * 用法
 * ----
 *   si2c_init();                                  // 释放两线 + 总线恢复
 *   if (!si2c_probe(0x68)) ...                    // 探地址
 *   si2c_write(0x68, 0x6B, buf, 1);               // 写寄存器
 *   si2c_read (0x68, 0x3B, buf, 14);              // 读寄存器（连读）
 *
 *===========================================================================*/

#ifndef SOFT_I2C_H
#define SOFT_I2C_H

/*----------------------------------------------------------------------------
 * 可配置项
 *--------------------------------------------------------------------------*/
#ifndef SI2C_GPIO_ODR
#define SI2C_GPIO_ODR (*(volatile unsigned int *)(-0x800))	/* 0xFFFF_F800 */
#endif
#ifndef SI2C_GPIO_IDR
#define SI2C_GPIO_IDR (*(volatile unsigned int *)(-0x7FC))	/* 0xFFFF_F804 */
#endif
#ifndef SI2C_SCL_BIT
#define SI2C_SCL_BIT 3
#endif
#ifndef SI2C_SDA_BIT
#define SI2C_SDA_BIT 2
#endif
#ifndef SI2C_DLY
#define SI2C_DLY 8
#endif

/*----------------------------------------------------------------------------
 * 运行期状态
 *
 *   本仓库后端已经支持具名全局变量（见 tools/cproc-qbe-cc/qbe-1.2/emit.c
 *   里关于 `.int/.fill/.bss` 与符号寻址的说明），所以这里直接用 static 变量。
 *--------------------------------------------------------------------------*/
static int si2c_scl_bit = SI2C_SCL_BIT;
static int si2c_sda_bit = SI2C_SDA_BIT;
static unsigned int si2c_dly_n = SI2C_DLY;

/* 改引脚 / 改速度。排查接线时用（遍历所有 (scl,sda) 组合）。 */
static void si2c_config(int scl_bit, int sda_bit, unsigned int dly_n)
{
	si2c_scl_bit = scl_bit;
	si2c_sda_bit = sda_bit;
	si2c_dly_n = dly_n;
}

/*----------------------------------------------------------------------------
 * 位级
 *--------------------------------------------------------------------------*/
static void si2c_dly(void)
{
	volatile unsigned int i;
	for (i = 0; i < si2c_dly_n; i = i + 1) {
	}
}

/* 准双向口的开漏语义：v=0 强拉低，v=1 释放（交给外部上拉） */
static void si2c_pin(int bit, int v)
{
	unsigned int m = 1u << bit;	/* 变量左移：移位量 <32，方向位 bit5=0 */
	unsigned int o = SI2C_GPIO_ODR;
	if (v)
		o = o | m;
	else
		o = o & ~m;
	SI2C_GPIO_ODR = o;
}

static int si2c_pin_get(int bit)
{
	return (int)((SI2C_GPIO_IDR >> bit) & 1u);
}

static void si2c_scl(int v)
{
	si2c_pin(si2c_scl_bit, v);
}

static void si2c_sda(int v)
{
	si2c_pin(si2c_sda_bit, v);
}

static int si2c_sda_get(void)
{
	return si2c_pin_get(si2c_sda_bit);
}

/* 空闲检查：两根线都释放后应被外部上拉读到 1。返回 1 = OK。
 * 读到 0 说明没上拉、总线被占住、或者 SDA/SCL 接错/短路。 */
static int si2c_lines_ok(void)
{
	si2c_sda(1);
	si2c_scl(1);
	si2c_dly();
	return (si2c_pin_get(si2c_sda_bit) && si2c_pin_get(si2c_scl_bit)) ? 1 : 0;
}

/* 总线恢复：上电 / CPU 复位时，从机很可能卡在**半个事务**里（SDA 被它拽着），
 * 这时直接发 START 是无效的。标准做法：SDA 放开，打 9 个 SCL 脉冲把残余位
 * 顶出去，再补一个 STOP。 */
static void si2c_bus_recover(void)
{
	int i;

	si2c_sda(1);
	si2c_scl(1);
	si2c_dly();
	for (i = 0; i < 9; i = i + 1) {
		si2c_scl(0);
		si2c_dly();
		si2c_scl(1);
		si2c_dly();
	}
	si2c_sda(0);			/* SCL 高时 SDA 低 -> 高 = STOP */
	si2c_dly();
	si2c_scl(1);
	si2c_dly();
	si2c_sda(1);
	si2c_dly();
}

/* 上电初始化：释放两线 + 总线恢复 */
static void si2c_init(void)
{
	si2c_sda(1);
	si2c_scl(1);
	si2c_bus_recover();
}

/*----------------------------------------------------------------------------
 * 帧级
 *--------------------------------------------------------------------------*/
static void si2c_start(void)
{
	si2c_sda(1);
	si2c_scl(1);
	si2c_dly();
	si2c_sda(0);			/* SCL 高时 SDA 下降 = START */
	si2c_dly();
	si2c_scl(0);
	si2c_dly();
}

static void si2c_stop(void)
{
	si2c_sda(0);
	si2c_dly();
	si2c_scl(1);
	si2c_dly();
	si2c_sda(1);			/* SCL 高时 SDA 上升 = STOP */
	si2c_dly();
}

static void si2c_wbit(int b)
{
	si2c_sda(b);			/* SCL 低时改 SDA */
	si2c_dly();
	si2c_scl(1);			/* 从机在这个上升沿采样 */
	si2c_dly();
	si2c_scl(0);
	si2c_dly();
}

static int si2c_rbit(void)
{
	int v;

	si2c_sda(1);			/* 释放，交给从机驱 */
	si2c_dly();
	si2c_scl(1);
	si2c_dly();
	v = si2c_sda_get();		/* 位中央采样 */
	si2c_scl(0);
	si2c_dly();
	return v;
}

/* 发一个字节；返回 1 = 从机 ACK。
 * 变量右移是本仓库后端支持的特性（方向位由 emit.c 补），见 README 说明。 */
static int si2c_put(unsigned int b)
{
	int i;

	for (i = 7; i >= 0; i = i - 1)
		si2c_wbit((int)((b >> i) & 1u));
	return si2c_rbit() == 0 ? 1 : 0;
}

/* 收一个字节；ack=1 表示发 ACK（还要继续读），0 = 发 NACK（最后一个字节） */
static unsigned int si2c_get(int ack)
{
	unsigned int v = 0;
	int i;

	for (i = 0; i < 8; i = i + 1)
		v = (v << 1) | (unsigned int)si2c_rbit();
	si2c_wbit(ack ? 0 : 1);
	return v;
}

/*----------------------------------------------------------------------------
 * 事务
 *--------------------------------------------------------------------------*/

/* 探一个 7 位地址：有器件 ACK 返回 1 */
static int si2c_probe(unsigned char addr7)
{
	int ok;

	si2c_start();
	ok = si2c_put(((unsigned int)addr7 << 1) | 0u);
	si2c_stop();
	return ok;
}

/* 写：addr7 从机地址，reg 寄存器号，data[0..n) 数据。返回 1 = 全程 ACK。
 * n 可以为 0（只发地址 + 寄存器号）。 */
static int si2c_write(unsigned char addr7, unsigned char reg,
		      unsigned char *data, int n)
{
	int ok, i;

	si2c_start();
	ok = si2c_put(((unsigned int)addr7 << 1) | 0u);
	if (ok)
		ok = si2c_put((unsigned int)reg);
	for (i = 0; ok && i < n; i = i + 1)
		ok = si2c_put((unsigned int)data[i]);
	si2c_stop();
	return ok;
}

/* 读：先写寄存器号，重复 START 后连读 n 个字节到 buf[0..n)。
 * 返回 1 = 地址与寄存器号都 ACK 过（数据阶段按 I2C 规矩由主机 NACK 收尾）。 */
static int si2c_read(unsigned char addr7, unsigned char reg,
		     unsigned char *buf, int n)
{
	int ok, i;

	si2c_start();
	ok = si2c_put(((unsigned int)addr7 << 1) | 0u);
	if (ok)
		ok = si2c_put((unsigned int)reg);
	if (ok) {
		si2c_start();		/* repeated start */
		ok = si2c_put(((unsigned int)addr7 << 1) | 1u);
	}
	if (ok) {
		for (i = 0; i < n; i = i + 1)
			buf[i] = (unsigned char)si2c_get(i != n - 1);
	}
	si2c_stop();
	return ok;
}

#endif /* SOFT_I2C_H */
