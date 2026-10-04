/*=============================================================================
 * fat32.h -- FAT32 **只读**：挂载 + 按短名找文件 + 跟簇链顺序读
 *
 *   #include "../soft-spi/soft_spi.h"
 *   #include "sd_spi.h"        // 提供 sd_read_block()
 *   #include "fat32.h"
 *
 *   if (!fat32_mount()) ...
 *   if (!fat32_open("MAIN.EXE")) ...
 *   while ((n = fat32_read(buf, sizeof buf)) > 0) ...
 *
 * 只做三件事，别的都不做
 * ----------------------
 *   挂载（找卷 + 解析 BPB）、在**根目录**里按 8.3 短名找一个文件、跟着簇链
 *   把它从头读到尾。没有写、没有子目录、没有 LFN、没有碎片整理、没有长文件名。
 *   够 bootloader 用了 —— 这也是"不要 FatFs"的理由：整份 FatFs 有 6800 行，
 *   而 block0 只有 16KB，光放代码就放不下。
 *
 * 怎么做到能脱离硬件单测
 * ----------------------
 *   本文件**只依赖一个原语**：
 *
 *       int sd_read_block(unsigned int blk, unsigned char *buf)
 *
 *   它在 sd_spi.h 里（真机），也可以在宿主机测试里换成"从镜像文件读"
 *   （见 test_fat32_host.c）。所以 BPB 偏移、簇号换算、目录项匹配这些最容易
 *   写错的地方，可以拿一张真卡的镜像在 PC 上一次跑完，不用上板。
 *
 * ⚠ 只有一个扇区缓冲 fs_sec
 * -------------------------
 *   RAM 金贵，所以数据扇区和 FAT 扇区共用 fs_sec。**fat32_next() 会覆盖
 *   fs_sec** —— 只能在一段数据扇区已经用完（拷出去/打完）之后调。
 *   fat32_read() 和 fat32_find_root() 里的时序都是按这个前提排的，
 *   改它们的时候务必保持。
 *===========================================================================*/

#ifndef FAT32_H
#define FAT32_H

/* 本库只要这一个原语（见文件头）。真机上是 sd_spi.h 里的定义，
 * 宿主机测试里是假的 —— 所以这里只声明，由 #include 的顺序保证先有定义。 */
static int sd_read_block(unsigned int blk, unsigned char *buf);

#define FAT32_SEC       512u
#define FAT32_EOC       0x0FFFFFF8u	/* >= 这个值就是簇链结束 */
#define FAT32_BAD       0x0FFFFFF7u

/* 目录项属性位 */
#define FAT32_A_RO      0x01u
#define FAT32_A_HID     0x02u
#define FAT32_A_SYS     0x04u
#define FAT32_A_VOL     0x08u
#define FAT32_A_DIR     0x10u
#define FAT32_A_LFN     0x0Fu	/* attr & 0x3F == 0x0F */

/*----------------------------------------------------------------------------
 * 状态：几何 + 打开的文件。
 *
 * 用全局而不是结构体，和 soft_spi.h / uart.h 一个风格：C 工具链一次只编一个
 * 源文件，单 TU 里静态全局最省事，也没有 accessor 的调用开销。
 *--------------------------------------------------------------------------*/
static unsigned char fs_sec[FAT32_SEC];	/* 唯一的扇区缓冲（见文件头） */

static unsigned int fs_found  = 0;	/* mount 过了 */
static unsigned int fs_vol    = 0;	/* 卷起始块号（VBR 所在）*/
static unsigned int fs_hidd   = 0;	/* BPB 里的 HiddSec，只用来对账 */
static unsigned int fs_spc    = 1;	/* 扇区/簇 */
static unsigned int fs_rsvd   = 0;	/* 保留扇区数 */
static unsigned int fs_nfat   = 0;	/* FAT 份数 */
static unsigned int fs_fatsz  = 0;	/* 每份 FAT 的扇区数 */
static unsigned int fs_rootclu= 0;	/* 根目录起始簇 */
static unsigned int fs_fat1   = 0;	/* FAT#1 起始块号 */
static unsigned int fs_data   = 0;	/* 数据区起始块号（簇 2 所在）*/
static unsigned int fs_club   = 512;	/* 一簇多少字节 */

/* 打开中的文件 */
static unsigned int fs_open   = 0;
static unsigned int fs_oclus  = 0;	/* 当前簇 */
static unsigned int fs_ooff   = 0;	/* 当前簇内字节偏移 */
static unsigned int fs_ogot   = 0;	/* 已经给出去的字节数 */
static unsigned int fs_osize  = 0;	/* 目录项里报的大小 */
static unsigned int fs_ofirst = 0;	/* 目录项里的首簇，诊断用 */

/* mount 时怎么找到卷的：0 = LBA0 本身就是 VBR，1 = 分区表，2 = 兜底 */
static unsigned int fs_how = 0;

static unsigned int fs8(unsigned char *p, unsigned int o)
{
	return (unsigned int)p[o];
}

static unsigned int fs16(unsigned char *p, unsigned int o)
{
	return (unsigned int)p[o] | ((unsigned int)p[o + 1u] << 8);
}

static unsigned int fs32(unsigned char *p, unsigned int o)
{
	return (unsigned int)p[o]
	     | ((unsigned int)p[o + 1u] << 8)
	     | ((unsigned int)p[o + 2u] << 16)
	     | ((unsigned int)p[o + 3u] << 24);
}

static int fs_is_fat32(unsigned char *s)
{
	/* 判据：引导扇区签名 + FSVer 那两字节（偏移 0x52 是文件系统类型串，
	 * mkfs 写的是 "FAT32   "）。不靠那串字符串认，只当辅助判据。 */
	if (fs8(s, 510u) != 0x55u || fs8(s, 511u) != 0xAAu)
		return 0;
	if (fs16(s, 0x0Bu) != 512u)		/* 每扇区字节数 */
		return 0;
	if (fs8(s, 0x10u) < 1u || fs8(s, 0x10u) > 4u)	/* FAT 份数 */
		return 0;
	if (fs32(s, 0x20u) == 0u)		/* TotSec32 不能是 0 */
		return 0;
	if (fs32(s, 0x24u) == 0u)		/* FATSz32 不能是 0（FAT16 才用 0x16）*/
		return 0;
	return 1;
}

/* 读一个扇区（不做缓存 —— 得让调用者知道 fs_sec 什么时候被换掉） */
static int fs_load(unsigned int blk)
{
	return sd_read_block(blk, fs_sec);
}

/* 数据区第 clu 簇的第 sub 个扇区 */
static int fs_load_clu(unsigned int clu, unsigned int sub)
{
	return sd_read_block(fs_data + (clu - 2u) * fs_spc + sub, fs_sec);
}

/*----------------------------------------------------------------------------
 * 挂载
 *
 * 卷在哪，三种可能（按顺序试）：
 *   1. LBA 0 本身就是 VBR —— 整卡一个文件系统，没有分区表；
 *   2. LBA 0 是 MBR，四个分区项里挑一个 FAT 类型的（0x0B/0x0C/0x06/0x0E）；
 *   3. 分区表是**空的**（本仓库那张卡就是：0x55AA 在，四项全 0），
 *      那就退回 2048 —— 这是实际烧录工具留下的样子。
 *
 * ⚠ 第 3 条不是"兜底一下图省事"：那张卡的 MBR 确实是空的，只写死 0 或只写死
 *   2048 都会在换一张卡的那天翻车，所以三条都留着。
 *--------------------------------------------------------------------------*/
static int fat32_mount(void)
{
	unsigned int i, lba = 0;

	fs_found = 0;
	fs_how = 0;

	/* ---- LBA 0 ---- */
	if (!fs_load(0u))
		return 0;

	if (fs_is_fat32(fs_sec)) {
		lba = 0;
		fs_how = 0;
	} else if (fs8(fs_sec, 510u) == 0x55u && fs8(fs_sec, 511u) == 0xAAu) {
		/* MBR：分区表从偏移 446 起，每项 16 字节 */
		for (i = 0; i < 4u; i = i + 1) {
			unsigned char *p = &fs_sec[446u + i * 16u];
			unsigned int type = fs8(p, 4u);
			unsigned int start = fs32(p, 8u);

			/* 0x0B/0x0C = FAT32（CHS/LBA），0x06/0x0E = FAT16（有些卡
			 * 工具会这么标，BPB 里其实还是 FAT32 结构）—— 先认下，
			 * 后面 fs_is_fat32() 会把 FAT16 挡掉。 */
			if (start != 0u &&
			    (type == 0x0Bu || type == 0x0Cu ||
			     type == 0x06u || type == 0x0Eu)) {
				lba = start;
				fs_how = 1;
				break;
			}
		}
	}

	if (lba == 0u) {
		if (fs_how == 1)
			return 0;		/* 分区表里有项但起始块是 0，不可信 */
		if (!fs_is_fat32(fs_sec)) {
			lba = 2048u;		/* 空分区表的兜底，见上面第 3 条 */
			fs_how = 2;
		}
	}

	/* ---- 读 VBR 并解析 BPB ---- */
	if (lba != 0u) {
		if (!fs_load(lba))
			return 0;
	}
	if (!fs_is_fat32(fs_sec))
		return 0;

	/* ⚠ 常量下标 vs 变量下标：2026-10 那次 C 工具链回归就死在这条路上
	 *   （`lui rd, <偏移>` 把符号丢了）。这里两种写法混着用，等于每次
	 *   mount 都顺手把那条路走一遍。 */
	fs_hidd    = fs32(fs_sec, 0x1Cu);	/* HiddSec */
	fs_spc     = fs8 (fs_sec, 0x0Du);	/* SecPerClus */
	fs_rsvd    = fs16(fs_sec, 0x0Eu);	/* RsvdSecCnt */
	fs_nfat    = fs8 (fs_sec, 0x10u);	/* NumFATs */
	fs_fatsz   = fs32(fs_sec, 0x24u);	/* FATSz32 */
	fs_rootclu = fs32(fs_sec, 0x2Cu);	/* RootClus */

	if (fs_spc == 0u || fs_rsvd == 0u || fs_nfat == 0u || fs_rootclu < 2u)
		return 0;

	fs_vol  = lba;
	fs_fat1 = lba + fs_rsvd;
	fs_data = fs_fat1 + fs_nfat * fs_fatsz;
	fs_club = fs_spc * FAT32_SEC;
	fs_found = 1;
	return 1;
}

/*----------------------------------------------------------------------------
 * FAT 表：第 clu 簇的下一簇
 *
 * ⚠ **会覆盖 fs_sec**，只能在一段数据扇区用完后再调（见文件头）。
 *--------------------------------------------------------------------------*/
static unsigned int fat32_next(unsigned int clu)
{
	unsigned int byteoff = clu * 4u;
	unsigned int blk     = fs_fat1 + (byteoff >> 9);
	unsigned int off     = byteoff & 511u;

	if (clu < 2u)
		return FAT32_EOC;
	if (!fs_load(blk))
		return FAT32_EOC;	/* 读失败当结束，绝不死循环 */
	return fs32(fs_sec, off) & 0x0FFFFFFFu;
}

/*----------------------------------------------------------------------------
 * "MAIN.EXE" -> 目录项里的 11 字节（空格填充、全大写）
 *
 * 目录项里名字是定长的，不转就得让调用者自己数空格，太容易错。
 *--------------------------------------------------------------------------*/
static void fs_name11(const char *s, unsigned char *out)
{
	int i;

	for (i = 0; i < 11; i = i + 1)
		out[i] = ' ';

	i = 0;
	while (*s != 0 && *s != '.' && i < 8) {
		unsigned char c = (unsigned char)*s++;
		if (c >= 'a' && c <= 'z')
			c = (unsigned char)(c - 32);
		out[i++] = c;
	}
	while (*s != 0 && *s != '.')
		s++;				/* 名字超过 8 个字符，丢掉多余的 */
	if (*s == '.')
		s++;
	i = 8;
	while (*s != 0 && i < 11) {
		unsigned char c = (unsigned char)*s++;
		if (c >= 'a' && c <= 'z')
			c = (unsigned char)(c - 32);
		out[i++] = c;
	}
}

/* 目录项和 want（11 字节，已大写）相等吗？目录项里的小写也认。 */
static int fs_name_eq(unsigned char *e, const unsigned char *want)
{
	int i;

	for (i = 0; i < 11; i = i + 1) {
		unsigned char a = (unsigned char)e[i];
		if (a >= 'a' && a <= 'z')
			a = (unsigned char)(a - 32);
		if (a != want[i])
			return 0;
	}
	return 1;
}

/* 在根目录里找 name（如 "MAIN.EXE"）。找到返回 1，填 *clu / *size。 */
static int fat32_find_root(const char *name, unsigned int *clu, unsigned int *size)
{
	unsigned char want[11];
	unsigned int c, sub;
	int ended = 0;

	if (!fs_found)
		return 0;
	fs_name11(name, want);

	c = fs_rootclu;
	while (!ended && c >= 2u && c < FAT32_EOC && c != FAT32_BAD) {
		for (sub = 0; sub < fs_spc && !ended; sub = sub + 1) {
			int n;

			/* ⚠ 这里之后不能再调 fs_load_clu —— 需要下一簇时
			 * fat32_next() 会覆盖 fs_sec，而那时本扇区已扫完。 */
			if (!fs_load_clu(c, sub))
				return 0;

			for (n = 0; n < 16; n = n + 1) {
				unsigned char *e = &fs_sec[(unsigned int)n * 32u];
				unsigned int attr;

				if (fs8(e, 0u) == 0x00u) {	/* 目录到尾了 */
					ended = 1;
					break;
				}
				if (fs8(e, 0u) == 0xE5u)	/* 已删除 */
					continue;
				attr = fs8(e, 11u);
				if ((attr & 0x3Fu) == FAT32_A_LFN)	/* 长文件名项 */
					continue;
				if (attr & FAT32_A_VOL)			/* 卷标 */
					continue;
				if (attr & FAT32_A_DIR)			/* 子目录 */
					continue;
				if (!fs_name_eq(e, want))
					continue;

				if (clu)
					*clu = (fs16(e, 20u) << 16) | fs16(e, 26u);
				if (size)
					*size = fs32(e, 28u);
				return 1;
			}
		}
		if (ended)
			break;
		c = fat32_next(c);		/* 必须在扫完本扇区之后（见上） */
	}
	return 0;
}

/*----------------------------------------------------------------------------
 * 根目录遍历（诊断/将来做启动菜单用）
 *
 *   fat32_root_reset();
 *   while (fat32_root_next(&e)) { ... 看 e[0..31] ... }
 *
 * 返回的是**原始 32 字节目录项**，LFN 项也会给出来（调用方自己按 attr 过滤）——
 * 排查"文件明明在卡上，为什么找不到"时，能看到 LFN 项本身很有用。
 * e 指向 fs_sec，**下次调用就失效**。
 *
 * ⚠ 和 fat32_next() 一样受"只有一个扇区缓冲"的约束：遍历中别去调
 *   fat32_read()/fat32_open()，它们会把 fs_sec 抢走。
 *
 * ⚠ 定义 FAT32_NO_ROOTLIST 可以**整块去掉**它。这不是洁癖：头文件里的
 *   static 函数**没有死代码消除** —— cproc 会把没调用到的函数也发出来，
 *   于是这一小段（遍历 + 名字格式化）无论谁 include 都要付 1.3KB 的代价。
 *   bootloader 在 16KB 的 block0 里，付不起。
 *--------------------------------------------------------------------------*/
#ifndef FAT32_NO_ROOTLIST

static unsigned int fr_clu = 0, fr_sub = 0, fr_idx = 0, fr_done = 1, fr_live = 0;

static void fat32_root_reset(void)
{
	fr_clu = fs_rootclu;
	fr_sub = 0;
	fr_idx = 0;
	fr_done = fs_found ? 0u : 1u;
	fr_live = 1;
}

static int fat32_root_next(unsigned char **ent)
{
	if (!fr_live || fr_done)
		return 0;

	for (;;) {
		unsigned char *e;

		if (fr_idx >= 16u) {			/* 本扇区扫完 */
			fr_idx = 0;
			fr_sub = fr_sub + 1u;
			if (fr_sub >= fs_spc) {		/* 本簇扫完 */
				unsigned int nx = fat32_next(fr_clu);
				if (nx < 2u || nx >= FAT32_EOC || nx == FAT32_BAD) {
					fr_done = 1;
					return 0;
				}
				fr_clu = nx;
				fr_sub = 0;
			}
		}
		if (!fs_load_clu(fr_clu, fr_sub)) {
			fr_done = 1;
			return 0;
		}
		e = &fs_sec[fr_idx * 32u];
		fr_idx = fr_idx + 1u;

		if (fs8(e, 0u) == 0x00u) {		/* 目录尾 */
			fr_done = 1;
			return 0;
		}
		if (fs8(e, 0u) == 0xE5u)		/* 已删除 */
			continue;
		*ent = e;
		return 1;
	}
}

/* 把目录项里的 8.3 名打成 "README.TXT" 的样子（out 至少 13 字节）。
 * 长文件名项（LFN）打不出来 —— 那玩意儿要拼好几项，本库不支持。 */
static void fat32_ent_name(unsigned char *e, char *out)
{
	int i, k = 0;

	if ((fs8(e, 11u) & 0x3Fu) == FAT32_A_LFN) {
		out[0] = '<';
		out[1] = 'L';
		out[2] = 'F';
		out[3] = 'N';
		out[4] = '>';
		out[5] = 0;
		return;
	}
	for (i = 0; i < 8; i = i + 1) {
		if (fs8(e, (unsigned int)i) == ' ')
			break;
		out[k++] = (char)fs8(e, (unsigned int)i);
	}
	if (fs8(e, 8u) != ' ') {
		out[k++] = '.';
		for (i = 8; i < 11; i = i + 1) {
			if (fs8(e, (unsigned int)i) == ' ')
				break;
			out[k++] = (char)fs8(e, (unsigned int)i);
		}
	}
	out[k] = 0;
}

#endif /* FAT32_NO_ROOTLIST */

/*----------------------------------------------------------------------------
 * 顺序读
 *--------------------------------------------------------------------------*/
static int fat32_open(const char *name)
{
	unsigned int c = 0, sz = 0;

	fs_open = 0;
	fs_ogot = 0;
	fs_ooff = 0;
	if (!fat32_find_root(name, &c, &sz))
		return 0;
	fs_ofirst = c;
	fs_osize  = sz;
	fs_oclus  = c;
	fs_open   = 1;
	return 1;
}

static unsigned int fat32_size(void)
{
	return fs_osize;
}

static unsigned int fat32_remaining(void)
{
	return fs_osize - fs_ogot;
}

/* 把接下来的最多 n 字节读进 dst。返回实际读到的字节数；0 = 读完或出错。
 * 大小按目录项报的 fs_osize 截断（目录项里的大小才是权威，簇链尾部可能
 * 还有整簇的垃圾）。 */
static unsigned int fat32_read(unsigned char *dst, unsigned int n)
{
	unsigned int got = 0;

	if (!fs_open)
		return 0;

	while (got < n && fs_ogot < fs_osize) {
		unsigned int insec, lim, i;

		if (fs_ooff >= fs_club) {	/* 本簇给完了，换下一簇 */
			unsigned int nx = fat32_next(fs_oclus);
			if (nx < 2u || nx >= FAT32_EOC || nx == FAT32_BAD)
				break;
			fs_oclus = nx;
			fs_ooff = 0;
		}
		/* fs_ooff 这里还是"上一扇区已取完"的状态，所以 fat32_next()
		 * 覆盖 fs_sec 是安全的（见文件头）。 */
		if (!fs_load_clu(fs_oclus, fs_ooff >> 9))
			break;

		insec = fs_ooff & 511u;
		lim = 512u - insec;
		if (lim > fs_osize - fs_ogot) lim = fs_osize - fs_ogot;
		if (lim > n - got)            lim = n - got;

		for (i = 0; i < lim; i = i + 1)
			dst[got + i] = fs_sec[insec + i];

		got     = got + lim;
		fs_ooff = fs_ooff + lim;
		fs_ogot = fs_ogot + lim;
	}
	return got;
}

#endif /* FAT32_H */
