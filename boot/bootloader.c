/*=============================================================================
 * bootloader.c -- 上电从 TF 卡把 MAIN.EXE 搬进 0x4000 然后跳过去
 *
 *   bash boot/mkboot.sh                                     # -> boot/build/bootloader.hex
 *   python3 tops/dbg/dbg_host.py --port /dev/ttyUSB2 \
 *       --prog boot/bootloader.c --no-run --no-verify       # 开发期：下载就跑
 *
 * 它干的活（每一步失败都会打串口 + LED 闪码，然后**重试**）
 * --------------------------------------------------------
 *   1. 软 SPI 初始化 SD 卡            （devices/sd-spi/sd_spi.h）
 *   2. 找卷 + 解析 BPB（挂载 FAT32）  （devices/sd-spi/fat32.h）
 *   3. 在根目录里找 MAIN.EXE
 *   4. 检查大小（0 < size <= 32KB）
 *   5. 逐块读出来，拷到 0x4000
 *   6. 跳 0x4000
 *
 * 载荷的约定（详见 boot/README.md）
 * --------------------------------
 *   裸二进制、加载地址 = 入口 = 0x4000、长度 = 文件大小。
 *   所以搬运这一步没有头部要解析 —— 从第 0 字节铺到第 size-1 字节就完事。
 *
 * LED 怎么用
 * ----------
 *   `pico_dbg_top.v:132` 是 `assign led = gpio_odr[3:0]` —— 板载 LED0..LED3
 *   镜像的是 **P0** 的 ODR 低 4 位（低电平点亮）。
 *
 *   ⚠ 以前写这里有陷阱：软 SPI 当时挂在 **P0** 上，MISO/MOSI/SCK/CS 正好是
 *     P0 的 gpio[2..5]，也就是 **LED2 就是 MISO、LED3 就是 MOSI**，动
 *     gpio_odr[3:2] 等于把 SPI 两根线按在地上，所以只能碰低两位。
 *     现在 SPI 搬到 **P1**（板载卡槽）了，P0 上没有任何 SPI 线，这个冲突
 *     不存在了 —— 但 `leds()` 还是只碰低两位，因为两颗灯够用了。
 *
 *   ⚠⚠ **别再用 `sospi_odr` 当 LED 的影子**：那个影子现在存的是 **P1** 的
 *     电平，拿它去 commit 会把 SCK/MOSI 按死。LED 直接写 P0 的 ODR
 *     （见下面 `GPIO0_ODR`）。
 *
 *   LED0 = 状态码，闪 n 下停一会儿，然后重试：
 *       1 下  SD 卡没起来（查线 / 上拉 / 供电 / 卡插没插）
 *       2 下  卡起来了但不是能认的 FAT32
 *       3 下  根目录里没有 MAIN.EXE
 *       4 下  文件大小不对（0 或 > 32KB）
 *       5 下  读文件中途断了
 *   LED1 = 进度：拷贝时每读一块翻一次。
 *   两颗一起快闪 3 下 = 成功，紧接着跳走。
 *
 * 内存图（为什么是 0x4000）
 * ------------------------
 *   0x0000-0x3FFF  block0 16K   bootloader 自己的代码 + 载荷的栈（向下长）
 *   0x4000-0xBFFF  data1-4 32K  **载荷**（= MAIN.EXE 的目标窗口；2026-10-17
 *                                data1-4 由 4K 加深到 8K，窗口从 16K 扩到 32K）
 *   0xC000 以上    未译码空洞（北桥静默成功，读写不报错也不保存）
 *   所以载荷必须 <= 32KB，超了尾部就落进空洞 —— 那种 bug 运行期完全没症状。
 *===========================================================================*/

/* 卡的后端：编译期二选一。
 *
 *   默认                SPI 模式（soft_spi.h + sd_spi.h）
 *   -D BOOT_SD_NATIVE   SD **原生模式 4-bit**（sd_native.h）
 *
 * 两个后端的接口是**刻意对齐**的（sd_init / sd_read_block / sd_ccs / sd_t_*），
 * 所以下面的搬运逻辑一行都不用分叉 —— 只有这一处 #include 不同。这也是当初
 * 把 sd_spi.h 和 sd_native.h 做成同一组接口名（而不是各起一套）的全部意义。
 *
 * ⚠ 用原生模式时卡必须**刚拔插过**：SPI 模式是单向门，见 sd_native.h 顶部。
 *
 * 引脚：两者都是板载卡槽 J7、都挂 GPIO 第二口 P1，映射是 sd_pins.h 的单一
 * 真相（本文件不再自己 #define 一套 —— 旧版在这里写死过 P0 的 2/3/4/5，
 * SPI 搬家到 P1 之后就成了错的）。sd_native.h 自己会带 sd_pins.h。 */
#ifdef BOOT_SD_NATIVE
#include "../devices/sd-native/sd_native.h"
#else
#include "../devices/sd-spi/sd_pins.h"
#include "../devices/soft-spi/soft_spi.h"
#include "../devices/sd-spi/sd_spi.h"
#endif

/* 两个"瘦身开关"：头文件里的 static 函数没有死代码消除（cproc 会把没调用到
 * 的也发出来），所以用不到的部分必须显式关掉，否则白占 block0 的空间。
 *   FAT32_NO_ROOTLIST  fat32.h 的根目录遍历（诊断用，这里用不到）
 *   UART_NO_RX         uart.h 的接收侧（bootloader 只发不收） */
#define FAT32_NO_ROOTLIST 1
#define UART_NO_RX 1

#include "../devices/std-uart/uart.h"
#include "../devices/sd-spi/fat32.h"

/*----------------------------------------------------------------------------
 * 配置
 *--------------------------------------------------------------------------*/
/* 后端名字，只用来打印 —— 板上跑的时候一眼能看出是哪条路 */
#ifdef BOOT_SD_NATIVE
#define BOOT_BACKEND "SD 原生模式 4-bit"
#else
#define BOOT_BACKEND "SPI 模式"
#endif

#define BOOT_FILE    "MAIN.EXE"
#define PAYLOAD_ADDR 0x4000u
#define PAYLOAD_MAX  0x8000u		/* 32KB（0x4000-0xBFFF），见文件头的内存图 */

/* 空转旋钮。本 SoC 每条单微步指令 9 拍，下面这个循环编译成 addi+bneq
 * 两条 ≈ 19 拍/圈（口径和 tops/dbg/prog/led_flow.s 的实测一致）。
 * 27MHz 下 200000 圈 ≈ 0.14 秒。 */
#define SPIN_STEP  200000u
#define SPIN_SHORT (SPIN_STEP / 4u)	/* 闪一下的亮/灭时长 ≈ 35ms */
#define SPIN_LONG  (SPIN_STEP * 6u)	/* 错误码之间的停顿 ≈ 0.85s */

typedef void (*entry_t)(void);

/* 自由运行定时器（定时器通道 0，每拍减 1）。只用来量"卡阶段"花了多久 ——
 * 这是两条后端差距最大的地方，打在串口上比讲道理直观。 */
#define TMR_CTRL  (*(volatile unsigned int *)(-0x1400))
#define TMR_LOAD  (*(volatile unsigned int *)(-0x13FC))
#define TMR_COUNT (*(volatile unsigned int *)(-0x13F8))

/*----------------------------------------------------------------------------
 * LED：板载 LED0..LED3 = **P0** 的 ODR 低 4 位（低电平点亮）
 *
 * ⚠ 一定要写 P0 的 ODR（0xFFFF_F800），**不是** soft_spi 的 `sospi_odr` ——
 *   那个影子现在存的是 P1（SPI 四根线）的电平，拿它 commit 会把 SCK/MOSI 按死。
 *
 * 高 4 位一律写 1（释放）：P0[1:0] 是定时器的计数输入脚，别顺手把它们拽低。
 *--------------------------------------------------------------------------*/
#define LED0 1u
#define LED1 2u

#define GPIO0_ODR (*(volatile unsigned int *)(-0x800))	/* 0xFFFF_F800 = GPIO P0 */

static void leds(unsigned int on)
{
	GPIO0_ODR = 0xF0u | ((~on) & 0x0Fu);	/* 低电平点亮；高 4 位释放 */
}

static void spin(unsigned int n)
{
	unsigned int i;
	for (i = 0; i < n; i = i + 1) {
		/* 空转。别让编译器把它优化掉 —— qbe 不做死循环消除，
		 * 而循环变量在寄存器里，所以这里确实是 n 圈。 */
	}
}

/* 失败：打串口 + LED0 闪 code 下 + 长停，然后**返回让主循环重试**。
 * 不做"停机"。卡没插好、卡是后来插上的、线松了 —— 这些都会自愈。 */
static void fail(unsigned int code, const char *msg)
{
	unsigned int i;

	uart_puts("[!!] ");
	uart_puts(msg);
	uart_puts("\r\n");
	for (i = 0; i < code; i = i + 1) {
		leds(LED0);
		spin(SPIN_SHORT);
		leds(0);
		spin(SPIN_SHORT);
	}
	spin(SPIN_LONG);
}

int main(void)
{
	unsigned char buf[512];
	unsigned int size, off, n, toggle;
	unsigned int t0, ticks;

	uart_init();
	leds(0);

	TMR_LOAD  = 0xFFFFFFFFu;
	TMR_COUNT = 0xFFFFFFFFu;
	TMR_CTRL  = 1u;

	uart_puts("\r\n\r\n=== bootloader: 从 TF 卡加载 " BOOT_FILE " ===\r\n");
	uart_puts("后端: " BOOT_BACKEND "\r\n");

	for (;;) {
		t0 = TMR_COUNT;

		/* ---- 1. 卡 ---- */
		if (!sd_init()) {
			fail(1u, "SD 卡初始化失败（CMD0/ACMD41 没起来：查接线、上拉、供电）");
			continue;
		}
		leds(LED0);
		uart_puts("[1/5] 卡就绪(" BOOT_BACKEND ")  CMD0=0x");
		uart_hex(sd_t_cmd0_r1, 2);
		uart_puts("  CMD8=0x"); uart_hex(sd_t_cmd8_r1, 2);
		uart_puts("  ACMD41 轮数="); uart_dec(sd_t_acmd41_loops);
		uart_puts("  OCR="); uart_hex(sd_t_ocr, 8);
		uart_puts(sd_ccs ? " CCS=1" : " CCS=0");
		uart_puts("\r\n");

		/* ---- 2. 文件系统 ---- */
		if (!fat32_mount()) {
			fail(2u, "不是能认的 FAT32：LBA0 / 分区表 / 2048 都没有像样的引导扇区");
			continue;
		}
		uart_puts("[2/5] 卷@"); uart_dec(fs_vol);
		uart_puts(" 簇="); uart_dec(fs_club);
		uart_puts("B  FAT="); uart_dec(fs_nfat);
		uart_puts("x"); uart_dec(fs_fatsz);
		uart_puts("扇区  根簇="); uart_dec(fs_rootclu);
		uart_puts("  数据区@"); uart_dec(fs_data);
		uart_puts("\r\n");

		/* ---- 3. 找文件 ---- */
		if (!fat32_open(BOOT_FILE)) {
			fail(3u, "根目录里没有 " BOOT_FILE);
			continue;
		}
		size = fat32_size();
		uart_puts("[3/5] " BOOT_FILE " 首簇="); uart_dec(fs_ofirst);
		uart_puts(" 大小="); uart_dec(size);
		uart_puts(" 字节\r\n");

		/* ---- 4. 大小 ---- */
		if (size < 4u || size > PAYLOAD_MAX) {
			fail(4u, "文件大小不对：要么是 0/太小，要么超过 32KB 的载荷窗口");
			continue;
		}
		uart_puts("[4/5] 大小 OK（窗口 32KB，还能再放 ");
		uart_dec(PAYLOAD_MAX - size);
		uart_puts(" 字节）\r\n");

		/* ---- 5. 搬 ---- */
		off = 0;
		toggle = 0;
		while ((n = fat32_read(buf, sizeof buf)) > 0) {
			unsigned char *dst = (unsigned char *)(PAYLOAD_ADDR + off);
			unsigned int i;

			for (i = 0; i < n; i = i + 1)
				dst[i] = buf[i];
			off = off + n;

			toggle = toggle ^ 1u;		/* LED1 = 进度心跳 */
			leds(LED0 | (toggle ? LED1 : 0u));
		}

		if (off != size) {
			fail(5u, "读文件中途断了：读到的字节数和目录项报的对不上");
			continue;
		}

		/* 落地检查：头 4 个字节不能全是 0（全 0 说明那块根本没写进去） */
		if (*((unsigned int *)(unsigned int)PAYLOAD_ADDR) == 0u) {
			fail(5u, "0x4000 处读回来是 0：搬运没生效");
			continue;
		}

		uart_puts("[5/5] 已搬到 0x4000：");
		for (off = 0; off < 8u; off = off + 1)
			uart_hex((unsigned int)((unsigned char *)(unsigned int)PAYLOAD_ADDR)[off], 2);
		uart_puts(" ...\r\n");

		/* 卡阶段总耗时（从 sd_init 到搬完）。156 字节的载荷下这个数**不是**
		 * 传输时间，而是"初始化 + 挂载 FAT + 几个 512B 块"的开销 ——
		 * 正好是两条后端差得最明显的地方。27MHz 下 ÷27000 = 毫秒。 */
		ticks = t0 - TMR_COUNT;
		uart_puts("[t ] 卡阶段 "); uart_dec(ticks);
		uart_puts(" 拍 = "); uart_dec(ticks / 27000u);
		uart_puts(" ms（" BOOT_BACKEND "）\r\n");

		/* ---- 成功：两颗一起快闪 3 下 ---- */
		for (off = 0; off < 3u; off = off + 1) {
			leds(LED0 | LED1);
			spin(SPIN_SHORT);
			leds(0);
			spin(SPIN_SHORT);
		}

		uart_puts("[>>] 跳 0x4000\r\n");
		((entry_t)PAYLOAD_ADDR)();

		/* 正常到不了这儿：载荷是 `for(;;)`。真回来了说明载荷自己
		 * 跑到底了 —— 那就当失败重来，别静默停在这。 */
		fail(5u, "载荷居然返回了（它应该自己死循环）");
	}
	return 0;
}
