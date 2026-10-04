/*=============================================================================
 * test_fat32_host.c -- 在 PC 上单测 fat32.h（不需要板子、不需要 SD 卡）
 *
 * ⚠ **这是给宿主机 gcc 的，别拿目标工具链（cproc/qbe）编它** —— 它用
 *   <stdio.h>、64 位文件偏移，那些东西板子上没有。
 *
 *   python3 devices/sd-spi/mk_testimg.py /tmp/fat32img
 *   gcc -Wall -Wextra -std=c11 -I devices/sd-spi \
 *       devices/sd-spi/test_fat32_host.c -o /tmp/test_fat32
 *   /tmp/test_fat32 /tmp/fat32img
 *
 * （或者一条 `bash devices/sd-spi/test_fat32.sh` 全干完。）
 *
 * 关键点
 * ------
 *   fat32.h 只依赖一个原语 `sd_read_block(blk, buf)`。真机上它在 sd_spi.h 里
 *   （走软 SPI），这里换成"从镜像文件读"—— 同一份 FAT 解析代码，两边跑。
 *   于是 BPB 偏移、簇号换算、目录项匹配、簇链跟随这些最容易写错又最难在板上
 *   看清的地方，可以在 PC 上一次跑完；上板只剩"SPI 通不通"这一个变数。
 *
 *   镜像由 mk_testimg.py 生成，其中 real.img 的几何**照抄真卡**（240MB 的 TF
 *   卡：卷在 2048、空分区表、1 扇区/簇、FAT 2x3749）。super.img 则专门覆盖
 *   一簇多扇区 + 碎片文件 + 大小不是簇整数倍 —— 这几种情况板上一时半会碰不到，
 *   而 fat32.h 的簇内偏移就是在那里最容易算错。
 *===========================================================================*/
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define FAT32_IMG_DIR_DEFAULT "/tmp/fat32img"

/*----------------------------------------------------------------------------
 * 假原语：从镜像文件读一个 512 字节块
 *----------------------------------------------------------------------------*/
static FILE *g_img = NULL;

static int sd_read_block(unsigned int blk, unsigned char *buf)
{
	long off = (long)blk * 512L;

	memset(buf, 0, 512);
	if (!g_img)
		return 0;
	if (fseek(g_img, off, SEEK_SET) != 0)
		return 0;
	return fread(buf, 1, 512, g_img) > 0;
}

#include "fat32.h"		/* 就是板上用的那一份，不是副本 */

/*----------------------------------------------------------------------------
 * 断言
 *----------------------------------------------------------------------------*/
static int g_pass = 0, g_fail = 0;

static void ck(int cond, const char *what)
{
	if (cond) {
		g_pass++;
		printf("  ok   %s\n", what);
	} else {
		g_fail++;
		printf("  FAIL %s\n", what);
	}
}

static void ck_u(unsigned int got, unsigned int want, const char *what)
{
	if (got == want) {
		g_pass++;
		printf("  ok   %s (=%u)\n", what, got);
	} else {
		g_fail++;
		printf("  FAIL %s：得到 %u(0x%X)，期望 %u(0x%X)\n",
		       what, got, got, want, want);
	}
}

/* 和 mk_testimg.py 的 mainexe() 是同一个确定性序列 */
static unsigned char want_byte(unsigned int i)
{
	return (unsigned char)((0xC0 + i) & 0xFF);
}

static int open_img(const char *dir, const char *name)
{
	char path[512];
	snprintf(path, sizeof path, "%s/%s", dir, name);
	if (g_img)
		fclose(g_img);
	g_img = fopen(path, "rb");
	if (!g_img)
		printf("!! 打不开 %s（先跑 python3 devices/sd-spi/mk_testimg.py）\n", path);
	return g_img != NULL;
}

/* 按**故意刁钻的分块大小**把文件读干净，逐字节比对 */
static void read_and_check(const char *label, unsigned int size)
{
	static const unsigned int chunk[] = { 7u, 100u, 1u, 512u, 1000u, 33u, 4096u };
	static unsigned char buf[4096];
	unsigned int got = 0;
	unsigned int ci = 0;
	int bad = 0;

	while (1) {
		unsigned int n = fat32_read(buf, chunk[ci % 7]);
		unsigned int i;

		if (n == 0)
			break;
		if (n > chunk[ci % 7]) {
			bad = 1;
			printf("     !! fat32_read 返回 %u > 请求的 %u\n", n, chunk[ci % 7]);
			break;
		}
		for (i = 0; i < n; i++) {
			if (buf[i] != want_byte(got + i)) {
				if (bad < 4)
					printf("     !! 偏移 %u：得到 %02X，期望 %02X\n",
					       got + i, buf[i], want_byte(got + i));
				bad++;
			}
		}
		got += n;
		ci++;
		if (ci > 100000u) {
			printf("     !! 读了一百万次还没完，疑似死循环\n");
			bad++;
			break;
		}
	}

	ck(!bad, label);
	ck_u(got, size, "总字节数");
	ck_u(fat32_remaining(), 0u, "读完后 remaining");
}

int main(int argc, char **argv)
{
	const char *dir = (argc > 1) ? argv[1] : FAT32_IMG_DIR_DEFAULT;

	printf("== real.img：复刻真卡（空分区表 + 卷在 2048 + 1 扇区/簇）==\n");
	if (open_img(dir, "real.img")) {
		ck(fat32_mount() == 1, "mount");
		ck_u(fs_how, 2u, "怎么找到卷的（2=空分区表兜底 2048）");
		ck_u(fs_vol, 2048u, "卷起始块");
		ck_u(fs_hidd, 2048u, "BPB 里的 HiddSec");
		ck_u(fs_spc, 1u, "扇区/簇");
		ck_u(fs_nfat, 2u, "FAT 份数");
		ck_u(fs_fatsz, 3749u, "每份 FAT 扇区数");
		ck_u(fs_rootclu, 2u, "根目录簇");
		ck_u(fs_fat1, 2080u, "FAT#1 起始块");
		ck_u(fs_data, 9578u, "数据区起始块");
		ck(fat32_open("MAIN.EXE") == 1, "open MAIN.EXE");
		ck_u(fat32_size(), 156u, "目录项报的大小");
		read_and_check("MAIN.EXE 内容逐字节一致（分块 7/100/1/512/1000/33/4096）", 156u);
		ck(fat32_open("README.TXT") == 1, "open README.TXT");
		ck_u(fat32_size(), 13u, "README 大小");
		ck(fat32_open("NOPE.BIN") == 0, "不存在的文件打不开");
	}

	printf("\n== parted.img：正常 MBR 分区表 ==\n");
	if (open_img(dir, "parted.img")) {
		ck(fat32_mount() == 1, "mount");
		ck_u(fs_how, 1u, "怎么找到卷的（1=分区表）");
		ck_u(fs_vol, 2048u, "卷起始块");
		ck(fat32_open("MAIN.EXE") == 1, "open MAIN.EXE");
		read_and_check("MAIN.EXE 内容逐字节一致", 156u);
	}

	printf("\n== super.img：无分区表(VBR@0) + 4 扇区/簇 + 碎片文件 ==\n");
	if (open_img(dir, "super.img")) {
		ck(fat32_mount() == 1, "mount");
		ck_u(fs_how, 0u, "怎么找到卷的（0=LBA0 就是 VBR）");
		ck_u(fs_vol, 0u, "卷起始块");
		ck_u(fs_spc, 4u, "扇区/簇");
		ck_u(fs_club, 2048u, "一簇字节数");
		ck(fat32_open("MAIN.EXE") == 1, "open MAIN.EXE");
		ck_u(fat32_size(), 5000u, "大小 5000（不是簇整数倍）");
		read_and_check("MAIN.EXE 跨 3 个不连续簇，逐字节一致", 5000u);
	}

	printf("\n== absent.img：能 mount，但没有 MAIN.EXE ==\n");
	if (open_img(dir, "absent.img")) {
		ck(fat32_mount() == 1, "mount");
		ck(fat32_open("MAIN.EXE") == 0, "open MAIN.EXE 必须失败");
	}

	if (g_img)
		fclose(g_img);

	printf("\n────────────────────────────\n");
	printf("总计: %d | %d 通过 | %d 失败\n", g_pass + g_fail, g_pass, g_fail);
	return g_fail ? 1 : 0;
}
