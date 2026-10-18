#include "all.h"

enum {
	Ki = -1, /* matches Kw and Kl */
};

static struct {
	short op;
	short cls;
	char *asm;
} omap[] = {
	{ Oadd,    Ki, "add %=, %0, %1" },
	{ Osub,    Ki, "sub %=, %0, %1" },
	{ Oneg,    Ki, "sub %=, r0, %1" },
	{ Oudiv,   Ki, "divu %=, %0, %1" },
	{ Ourem,   Ki, "remu %=, %0, %1" },
	{ Omul,    Ki, "mulu %=, %0, %1" },
	{ Oand,    Ki, "and %=, %0, %1" },
	{ Oor,     Ki, "or %=, %0, %1" },
	{ Oxor,    Ki, "xor %=, %0, %1" },
	{ Oshr,    Ki, "shri %=, %0, %1" },
	{ Oshl,    Ki, "shl %=, %0, %1" },
	{ Ocsltl,  Ki, "cmp %=, %0, %1\n\tshri %=, %=, 31" },
	{ Ocultl,  Ki, "cmpu %=, %0, %1\n\tshri %=, %=, 31" },

	{ Ocopy,   Ki, "mv %=, %0" },
	{ Oswap,   Ki, "mv %?, %0\n\tmv %0, %1\n\tmv %1, %?" },
	{ Ornez,   Ki, "cmpu %=, %0, r0" },
	/* Oreqz uses subi+addi (invert cmpu) — handled in emitins() */
	/* ↓ 死代码，注释保留只为可追溯（原本的用途是**寄存器间接调用**：
	 *   arm64 就是这么用的 —— case Ocall: 对非 RCon 的目标 `goto Table`，
	 *   由表项 "blr %L0" 发间接调用）。
	 *   myrisc32 的 case Ocall: 把两种目标都自己发了（符号 → jal ra, r0, @sym；
	 *   寄存器 → jalr ra, %0, 0），永远落不到 Table: 查表，本行不可达。
	 *   它本身也是错的：`jalr rs`（单操作数）是 RISC-V 汇编器的省略写法
	 *   （＝ jalr ra, rs, 0），myrisc32 的 jalr 是**三操作数**、无省略形式，
	 *   真走到只会报 "错误：期望 ','"。这行是从 rv64/emit.c 抄来的，
	 *   在那边同样不可达。 */
	/* { Ocall,   Kw, "jalr %0" }, */
	{ NOp, 0, 0 }
};

static char *rname[] = {
	[A0] = "a0", "a1", "a2", "a3",
	[T0] = "t0", "t1", "t2", "t3",
	[S0] = "s0", "s1", "s2", "s3",
	[ZR] = "zero",
	[RA] = "ra",
	[SP] = "sp",
	[GP] = "gp",
};

static int64_t
slot(Ref r, Fn *fn)
{
	int s;

	s = rsval(r);
	assert(s <= fn->slot);
	if (s < 0)
		return 4 * -s;
	else
		return -4 * (fn->slot - s);
}

static void
emitaddr(Con *c, FILE *f)
{
	assert(c->sym.type == SGlo);
	fputs(str(c->sym.id), f);
	if (c->bits.i)
		fprintf(f, "+%"PRIi64, c->bits.i);
}

/* 和 emitaddr 一样，只是前面多一个 `@` —— 那是本仓库汇编器里"PC 相对"的
 * 记号（分支、jal 都用它）。只有配 auipc 的那一对才用它。
 *
 * ⚠ 两行（auipc 与 addi）**必须用完全相同的符号和 addend**：高 20 位与
 *   低 12 位要从同一个 (sym+N) 算出来。不一致时拼出来是错地址，而且
 *   "汇编能过、链接也不报错"——所以汇编器/链接器专门校验这一条
 *   （见 tools/assembler/src/ldcore.c 的 REL_PCREL_LO12）。 */
static void
emitaddr_pcrel(Con *c, FILE *f)
{
	assert(c->sym.type == SGlo);
	fputc('@', f);
	emitaddr(c, f);
}

static void
emitf(char *s, Ins *i, Fn *fn, FILE *f)
{
	Ref r;
	int c;
	Con *pc;
	int64_t offset;

	fputc('\t', f);
	for (;;) {
		while ((c = *s++) != '%')
			if (!c) {
				fputc('\n', f);
				return;
			} else
				fputc(c, f);
		switch ((c = *s++)) {
		default:
			die("invalid escape");
		case '?':
			/* 暂存一律用 gp：t0 是**可分配**寄存器，当前活值可能
			 * 正好在 t0 里（见下面 Oreqz/Oextub 的注释）。 */
			fputs("gp", f);
			break;
		case '=':
		case '0':
			r = c == '=' ? i->to : i->arg[0];
			assert(isreg(r));
			fputs(rname[r.val], f);
			break;
		case '1':
			r = i->arg[1];
			switch (rtype(r)) {
			default:
				die("invalid second argument");
			case RTmp:
				assert(isreg(r));
				fputs(rname[r.val], f);
				break;
			case RCon:
				pc = &fn->con[r.val];
				assert(pc->type == CBits);
				assert(pc->bits.i >= -32768 && pc->bits.i < 32768);
				fprintf(f, "%d", (int)pc->bits.i);
				break;
			}
			break;
		case 'M':
			c = *s++;
			assert(c == '0' || c == '1');
			r = i->arg[c - '0'];
			switch (rtype(r)) {
			default:
				die("invalid address argument");
			case RTmp:
				assert(isreg(r));
				fprintf(f, "%s, 0", rname[r.val]);
				break;
			case RCon:
				pc = &fn->con[r.val];
				assert(pc->type == CAddr);
				emitaddr(pc, f);
				fprintf(f, ", t0");
				break;
			case RSlot:
				offset = slot(r, fn);
				assert(offset >= -32768 && offset <= 32767);
				fprintf(f, "s0, %d", (int)offset);
				break;
			}
			break;
		}
	}
}

static void
loadaddr(Con *c, char *rn, FILE *f)
{
	assert(c->sym.type == SGlo);
	/* `auipc rn, @sym` + `addi rn, rn, @sym` 是汇编器认的"PC 相对取符号地址"
	 * 一对（见 doc/assembly_syntax.md 的「操作数格式」§3）：
	 *     h = (D + 0x800) >> 12          D = (sym + N) - 本条 auipc 的地址
	 *     l = D - (h << 12)
	 * 两条合起来 rn == &sym，而且**与加载地址无关**。
	 *
	 * ⚠ 这里原来是 `lui rn, sym` + `addi rn, rn, sym` —— 那是**绝对**地址，
	 *   链接期就被 --text-base 焊死了。同一个镜像换个加载地址，取到的还是
	 *   老地方；而北桥对未译码地址是"静默成功"（done=ready=1），所以症状
	 *   不是崩，是数据悄悄不对。改成这一对之后**代码本身是 PIC 的**。
	 *
	 * ⚠ 偏移（`sym+N`）两行都要带，且必须一致 —— 见 emitaddr_pcrel 的说明。
	 *
	 * ⚠ **数据段里的符号引用不在这里**：`char *tbl[] = {..}` 那种由 qbe
	 *   核心的 emitdat() 发成 `.quad sym`，那是绝对地址（"代码 PIC、数据
	 *   不 PIC"）。目前那类写法在本仓库里用不到；真要写，行为见
	 *   tools/assembler/src/parser.c 对未知 .directive 的处理。
	 *
	 * 历史：更早这里在 c->bits.i != 0 时只发 `lui rn, <bits>`，**把符号整个
	 *   丢掉**：`&sec[13]` 被编成 `&13`，读回来是随机内存。修在汇编器里加
	 *   `label + N` 之后才敢真的发偏移 —— PC 相对这一版沿用同一个偏移路径。 */
	if (c->bits.i < -2147483647LL - 1 || c->bits.i > 2147483647LL)
		die("global offset out of range");
	fprintf(f, "\tauipc %s, ", rn);
	emitaddr_pcrel(c, f);
	fprintf(f, "\n\taddi %s, %s, ", rn, rn);
	emitaddr_pcrel(c, f);
	fputc('\n', f);
}

static void
loadcon(Con *c, int r, int k, FILE *f)
{
	char *rn;
	int64_t n;

	(void)k;
	rn = rname[r];
	switch (c->type) {
	case CAddr:
		loadaddr(c, rn, f);
		break;
	case CBits:
		n = c->bits.i;
		n = (int32_t)n;
		if (n >= -32768 && n <= 32767) {
			fprintf(f, "\tli %s, %"PRIi64"\n", rn, n);
		} else {
			/* li only supports 16-bit; use lui + addi for larger */
			uint32_t lo = (uint32_t)n & 0xFFF;
			uint32_t hi = ((uint32_t)n + 0x800) >> 12;
			fprintf(f, "\tlui %s, %u\n\taddi %s, %s, %d\n",
				rn, hi,
				rn, rn,
				(int)(lo & 0x800 ? lo | 0xFFFFF000 : lo));
		}
		break;
	default:
		die("invalid constant");
	}
}

static void
fixmem(Ref *pr, Fn *fn, FILE *f)
{
	Ref r;
	int64_t s;

	r = *pr;
	if (rtype(r) == RSlot) {
		s = slot(r, fn);
		if (s < -32768 || s > 32767) {
			/* 同样用 gp 当暂存：t0 是可分配的，可能正存着活值。
			 * （这条路径要求栈偏移超出 16 位，当前程序都够不着，但
			 *   一旦够着就是静默算错，索性一起改对。） */
			fprintf(f, "\tli gp, %"PRId64"\n", s);
			fprintf(f, "\tadd gp, s0, gp\n");
			*pr = TMP(GP);
		}
	}
}



/*
 * 8→32 / 16→32 符号扩展（in place，rt 可以等于源寄存器）。
 * ISA 只有逻辑右移，所以用"取符号位 → sub 0 得到全 0/全 1 → 左移 → or"合成。
 * （ISA 的 lb 是**零扩展**读，见 doc/abi.md；有符号 char 的扩展只能在这里补。）
 */
static void
emit_sext8(char *rt, FILE *f)
{
	fprintf(f, "\tshli %s, %s, 24\n", rt, rt);
	fprintf(f, "\tshri gp, %s, 31\n", rt);
	fprintf(f, "\tsub gp, r0, gp\n");
	fprintf(f, "\tshli gp, gp, 8\n");	/* 符号填满 bit31..8 */
	fprintf(f, "\tshri %s, %s, 24\n", rt, rt);
	fprintf(f, "\tor %s, %s, gp\n", rt, rt);
}

static void
emit_sext16(char *rt, FILE *f)
{
	fprintf(f, "\tshli %s, %s, 16\n", rt, rt);
	fprintf(f, "\tshri gp, %s, 31\n", rt);
	fprintf(f, "\tsub gp, r0, gp\n");
	fprintf(f, "\tshli gp, gp, 16\n");
	fprintf(f, "\tshri %s, %s, 16\n", rt, rt);
	fprintf(f, "\tor %s, %s, gp\n", rt, rt);
}

/*
 * 单字节读的公共合成（loadsb / loadub 共用）—— ISA 有 lb，但它是**零扩展**，
 * 所以 loadsb 要自己补 8→32 符号扩展。
 */
static void
emit_load8(Ref addr, int to, Fn *fn, FILE *f, int sign)
{
	char *rt = rname[to];

	if (rtype(addr) == RTmp) {
		assert(isreg(addr));
		fprintf(f, "\tlb %s, %s, 0\n", rt, rname[addr.val]);
	} else if (rtype(addr) == RSlot) {
		int64_t off = slot(addr, fn);
		fprintf(f, "\tlb %s, s0, %"PRId64 "\n", rt, off);
	} else {
		Con *pc = &fn->con[addr.val];
		if (pc->type != CAddr)
			die("invalid load8 address");
		loadaddr(pc, "gp", f);
		fprintf(f, "\tlb %s, gp, 0\n", rt);
	}

	if (sign)
		emit_sext8(rt, f);
}

/*
 * 16 位读的公共合成（loaduh / loadsh 共用）—— ISA 没有 lh，用两条 lb：
 *
 *   lb   gp, base, off+1     高字节（先读高字节：若 to == base，第二条 lb
 *   lb   to, base, off       低字节   才覆盖基址，基址只在这条里"读后写"）
 *   to = (to << 24) >> 24    两个字节都归一到 8 位（不依赖 lb 是符号扩展
 *   gp = (gp << 24) >> 24    还是零扩展 —— 两种硬件语义下结果都一样）
 *   gp = gp << 8
 *   to = to | gp
 *
 * sign=1（loadsh）再做一次 16→32 符号扩展：
 *   gp = to >> 15            取 bit15 当符号
 *   gp = -gp                 0 或 0xFFFFFFFF
 *   gp = gp << 16            0 或 0xFFFF0000
 *   to = to | gp
 *
 * gp 是 RGLOB 里的 scratch，寄存器分配器永远不会分配它。
 */
static void
emit_load16(Ref addr, int to, Fn *fn, FILE *f, int sign)
{
	char *rt = rname[to];

	if (rtype(addr) == RTmp) {
		assert(isreg(addr));
		/* 先高后低：to 可能与 addr 是同一个寄存器 */
		fprintf(f, "\tlb gp, %s, 1\n", rname[addr.val]);
		fprintf(f, "\tlb %s, %s, 0\n", rt, rname[addr.val]);
	} else if (rtype(addr) == RSlot) {
		int64_t off = slot(addr, fn);
		fprintf(f, "\tlb gp, s0, %"PRId64 "\n", off + 1);
		fprintf(f, "\tlb %s, s0, %"PRId64 "\n", rt, off);
	} else {
		Con *pc = &fn->con[addr.val];
		if (pc->type != CAddr)
			die("invalid load16 address");
		/* 具名全局：地址先载进 gp；to 是临时寄存器，不会与 gp 相同 */
		loadaddr(pc, "gp", f);
		fprintf(f, "\tlb %s, gp, 0\n", rt);
		fprintf(f, "\tlb gp, gp, 1\n");
	}

	fprintf(f, "\tshli %s, %s, 24\n", rt, rt);
	fprintf(f, "\tshri %s, %s, 24\n", rt, rt);
	fprintf(f, "\tshli gp, gp, 24\n");
	fprintf(f, "\tshri gp, gp, 24\n");
	fprintf(f, "\tshli gp, gp, 8\n");
	fprintf(f, "\tor %s, %s, gp\n", rt, rt);

	if (sign)
		emit_sext16(rt, f);
}

static void
emitins(Ins *i, Fn *fn, FILE *f)
{
	int o;
	char *rn;
	int64_t s;
	Con *con;

	switch (i->op) {
	default:
		if (isload(i->op))
			fixmem(&i->arg[0], fn, f);
		else if (isstore(i->op))
			fixmem(&i->arg[1], fn, f);
		/* R-type with immediate: use addi if available, else load into t0 */
		if (rtype(i->arg[1]) == RCon && !isstore(i->op)) {
			if (i->op == Oshl) {
				/* 移位量是常数 → 用**立即数**形式 shli。
				 * 汇编器的 `shl` 只收寄存器（`shli` 才是立即数形式），
				 * 所以不能靠 omap 那条 "shl %=, %0, %1" —— %1 是常数时
				 * 汇编器会报"期望寄存器"。
				 * isel 把"乘以 2 的幂"削成 Oshl 时给的正是常数移位量。 */
				con = &fn->con[i->arg[1].val];
				assert(con->type == CBits);
				fprintf(f, "\tshli %s, %s, %d\n",
					rname[i->to.val],
					rname[i->arg[0].val],
					(int)con->bits.i);
				return;
			}
			if (i->op == Oadd) {
				/* addi rd, rs1, imm */
				con = &fn->con[i->arg[1].val];
				assert(con->type == CBits);
				assert(con->bits.i >= -32768 && con->bits.i < 32768);
				fprintf(f, "\taddi %s, %s, %d\n",
					rname[i->to.val],
					rname[i->arg[0].val],
					(int)con->bits.i);
				return;
			}
			if (i->op == Oand || i->op == Oor || i->op == Oxor
			|| i->op == Osub || i->op == Omul) {
			con = &fn->con[i->arg[1].val];
			assert(con->type == CBits);
			/* ⚠ 常量**不能**装进 t0 当暂存。
			 *
			 * t0 是**可分配**的（它只在 myrisc32_rsave 里、不在 RGLOB 里），
			 * 于是 `arg[0]` 或 `to` 完全可能就是 t0 —— 这时 "li t0, c" 会把
			 * 操作数本身覆盖掉，再发 `xor t0, t0, t0` 结果恒为 0。
			 * 实测踩到：QBE 把 `!(a < b)`（也就是 C 里的 `a >= b`）lower 成
			 * `1 ^ (a<b)`，比较结果恰好分到 t0，于是**有符号 `>=` 编出来恒假**，
			 * `while (v >= n)` 循环一次都不进 —— 除法辅助函数恒返回 0。
			 * （无符号比较没暴露，是因为结果分到了别的寄存器。）
			 *
			 * 改用 gp：它在 RGLOB 里，寄存器分配器**永远不会**分配它，生成
			 * 代码也从不使用它，所以当暂存绝对安全。 */
			loadcon(con, GP, i->cls, f);
			i->arg[1] = TMP(GP);
		}
	}
		/* 变量右移（Oshr，移位量是寄存器）。
		 *
		 * ISA 的移位是**统一移位**，方向由移位量自己的 bit5 决定
		 * （alu.v）：
		 *     shift_sign = p2[5];  shift_bits = p2[4:0];
		 *     OP_GSHL: shift_sign ? p1 >> shift_bits : p1 << shift_bits
		 * 立即数那条（omap 的 "shri %=, %0, %1"）由**汇编器**把 simm[5]
		 * 置 1，所以常量右移一直是对的；寄存器那条没人管 bit5，于是
		 * `shr rd, rs1, rs2` 实际退化成**左移** —— `(b >> i) & 1` 在 i>0
		 * 时恒为 0。当初一段逐位发 I2C 地址的 C 程序，地址高 7 位全发成
		 * 0，任何从机都不 ACK，却看起来"时序完全正常"，查了很久接线。
		 *
		 * 这里把 bit5 补上：gp = 移位量 | 0x20。gp 在 RGLOB 里，分配器
		 * 永远不会分配它，当暂存安全（同上面常量那条）。
		 *
		 * ⚠ 两点限制，写 C 的人要知道：
		 *   1. `>>` 是**逻辑**右移（Verilog 对无符号数 `p1 >> shift_bits`），
		 *      **没有算术右移** —— 负数 `>>` 拿不到符号扩展。
		 *   2. 移位量 >= 32 是未定义行为（只取 [4:0]），C 里本来也 UB。 */
		if (i->op == Oshr && rtype(i->arg[1]) == RTmp) {
			assert(isreg(i->arg[1]));
			fprintf(f, "\tli gp, 32\n"
				   "\tor gp, %s, gp\n"
				   "\tshl %s, %s, gp\n",
				rname[i->arg[1].val],
				rname[i->to.val],
				rname[i->arg[0].val]);
			return;
		}
		/* 算术右移（sar）—— ISA 只有逻辑右移（shri / shr），
		 * 所以常数移位量下用"逻辑右移 + 符号填充"合成：
		 *   to = src >> n            (逻辑)
		 *   gp = src >> 31           (0/1)
		 *   gp = 0 - gp              (0 / 0xFFFFFFFF)
		 *   gp = gp << (32-n)
		 *   to = to | gp
		 * gp 在 RGLOB 里，寄存器分配器永远不会分配它（同上面两条路径）。
		 *
		 * 限制：**只支持常数移位量**。uC/OS-II 里全部是常数（>>8、>>3）。
		 * 变量移位量要另加代码（先算 32-n，再用 shl/shr 的寄存器形式）。 */
		if (i->op == Osar) {
			Ref src = i->arg[0];
			Con *c;

			if (rtype(i->arg[1]) != RCon)
				die("myrisc32: sar with register shift amount");
			c = &fn->con[i->arg[1].val];
			assert(c->type == CBits);
			s = c->bits.i;
			if (s < 0 || s > 31)
				die("myrisc32: bad sar amount %"PRId64, s);
			assert(isreg(src));
			if (s == 0) {
				fprintf(f, "\tmv %s, %s\n",
					rname[i->to.val], rname[src.val]);
				return;
			}
			/* 顺序：先算符号位（用原始 src），再做逻辑右移 ——
			 * to 可能和 src 是同一个寄存器，先移会丢掉符号。 */
			fprintf(f, "\tshri gp, %s, 31\n", rname[src.val]);
			fprintf(f, "\tsub gp, r0, gp\n");
			fprintf(f, "\tshli gp, gp, %"PRId64 "\n", 32 - s);
			fprintf(f, "\tshri %s, %s, %"PRId64 "\n",
				rname[i->to.val], rname[src.val], s);
			fprintf(f, "\tor %s, %s, gp\n",
				rname[i->to.val], rname[i->to.val]);
			return;
		}
	Table:
		for (o=0;; o++) {
			if (omap[o].op == NOp)
				die("no match for %s(%c)",
					optab[i->op].name,
					"wlsd"[i->cls]);
			if (omap[o].op == i->op)
			if (omap[o].cls == i->cls
			|| (omap[o].cls == Ki && KBASE(i->cls) == 0))
				break;
		}
		emitf(omap[o].asm, i, fn, f);
		break;
	case Ostoreh:
	{
		/* 16 位存（storeh）—— ISA 没有 sh，拆成两条 sb。
		 *   sb base, data, off      （低字节）
		 *   shri gp, data, 8        （gp 当暂存，RGLOB 不会被分配）
		 *   sb base, gp, off+1      （高字节）
		 */
		Ref data = i->arg[0];
		Ref addr = i->arg[1];
		int con;

		con = (rtype(data) == RCon);
		if (con) {
			loadcon(&fn->con[data.val], GP, i->cls, f);
			data = TMP(GP);
		}
		assert(isreg(data));
		if (rtype(addr) == RTmp) {
			assert(isreg(addr));
			fprintf(f, "\tsb %s, %s, 0\n",
				rname[addr.val], rname[data.val]);
			fprintf(f, "\tshri gp, %s, 8\n", rname[data.val]);
			fprintf(f, "\tsb %s, gp, 1\n", rname[addr.val]);
		} else if (rtype(addr) == RSlot) {
			int64_t off = slot(addr, fn);
			fprintf(f, "\tsb s0, %s, %"PRId64 "\n",
				rname[data.val], off);
			fprintf(f, "\tshri gp, %s, 8\n", rname[data.val]);
			fprintf(f, "\tsb s0, gp, %"PRId64 "\n", off + 1);
		} else {
			Con *pc = &fn->con[addr.val];
			if (pc->type != CAddr)
				die("invalid storeh address");
			if (con)
				die("storeh: const value to global not supported");
			/* 全局地址：要同时拿住"基址"和"高字节"，而 scratch 只有 gp。
			 * 不能 `shri data, data, 8` —— data 在 store 之后可能还有
			 * 别的使用者（QBE 的 SSA 值允许多次使用）。所以先把 data
			 * 压到栈上，用它自己的寄存器当基址，最后再恢复 data。
			 * （全局 16 位变量不常见，多几条指令无所谓；RTmp/RSlot
			 *   两种常见形式仍然只用 gp，见上面两条分支。） */
			loadaddr(pc, "gp", f);
			fprintf(f, "\tsb gp, %s, 0\n", rname[data.val]);
			fprintf(f, "\taddi sp, sp, -8\n");
			fprintf(f, "\tsw sp, %s, 0\n", rname[data.val]);
			loadaddr(pc, rname[data.val], f);
			fprintf(f, "\tlw gp, sp, 0\n");
			fprintf(f, "\tshri gp, gp, 8\n");
			fprintf(f, "\tsb %s, gp, 1\n", rname[data.val]);
			fprintf(f, "\tlw %s, sp, 0\n", rname[data.val]);
			fprintf(f, "\taddi sp, sp, 8\n");
		}
		break;
	}
	case Ostoreb:
	case Ostorew:
	case Ostorel:
	{
		/* Store: sb/sw rs1(base), rs2(data), imm16 */
		Ref data = i->arg[0];
		Ref addr = i->arg[1];
		assert(isreg(data));
		if (rtype(addr) == RTmp) {
			assert(isreg(addr));
			fprintf(f, "\t%s %s, %s, 0\n",
				i->op == Ostoreb ? "sb" : "sw",
				rname[addr.val],
				rname[data.val]);
		} else if (rtype(addr) == RSlot) {
			/* Direct store to stack slot (no double indirection).
			 * 槽位是相对**帧顶 s0** 的（见序言里 s0 的说明），不能用 sp。 */
			int off = slot(addr, fn);
			fprintf(f, "\t%s s0, %s, %d\n",
				i->op == Ostoreb ? "sb" : "sw",
				rname[data.val], off);
		} else {
			Con *pc = &fn->con[addr.val];
			if (pc->type == CAddr) {
				/* 具名全局（`static int x;` 这种）的**直接**存取。
				 * 原来发的是 `<sym>, t0` 这种伪指令 —— 本仓库的汇编器
				 * 并不认识它（早期直接报"未知指令"，现在会被当成别的
				 * 东西静默放过，编出来的结果就是错的）。改成标准两步：
				 * 先把符号地址载进 gp，再按 [gp+0] 间接存取。
				 * gp 在 RGLOB 里，寄存器分配器永远不会分配它。 */
				loadaddr(pc, "gp", f);
				fprintf(f, "\t%s gp, %s, 0\n",
					i->op == Ostoreb ? "sb" : "sw",
					rname[data.val]);
			} else {
				die("invalid store address");
			}
		}
		break;
	}
	case Oloaduh:
		/* 无符号 16 位读（loaduh）—— ISA 没有 lh，见 emit_load16() */
		assert(isreg(i->to));
		emit_load16(i->arg[0], i->to.val, fn, f, 0);
		break;
	case Oloadsh:
		/* 有符号 16 位读（loadsh）—— 同样两条 lb + 16→32 符号扩展 */
		assert(isreg(i->to));
		emit_load16(i->arg[0], i->to.val, fn, f, 1);
		break;
	case Oloadsb:
		/* 有符号 char 读：lb 是零扩展，必须再补 8→32 符号扩展 */
		assert(isreg(i->to));
		emit_load8(i->arg[0], i->to.val, fn, f, 1);
		break;
	case Oloadub:
		/* 无符号 char 读：lb 本身就是零扩展 */
		assert(isreg(i->to));
		emit_load8(i->arg[0], i->to.val, fn, f, 0);
		break;
	case Oloadsw:
	case Oloaduw:
	case Oload:
	{
		/* Load: lb/lw rd(dest), rs1(base), imm16 */
		Ref addr = i->arg[0];
		assert(isreg(i->to));
		if (rtype(addr) == RTmp) {
			assert(isreg(addr));
			fprintf(f, "\tlw %s, %s, 0\n",
				rname[i->to.val],
				rname[addr.val]);
		} else if (rtype(addr) == RSlot) {
			/* 同上：槽位相对帧顶 s0。 */
			int off = slot(addr, fn);
			fprintf(f, "\tlw %s, s0, %d\n",
				rname[i->to.val], off);
		} else {
			Con *pc = &fn->con[addr.val];
			if (pc->type == CAddr) {
				/* 同 Ostore：具名全局的直接读，先把地址载进 gp。 */
				loadaddr(pc, "gp", f);
				fprintf(f, "\tlw %s, gp, 0\n",
					rname[i->to.val]);
			} else {
				die("invalid load address");
			}
		}
		break;
	}
	case Ocopy:
		if (req(i->to, i->arg[0]))
			break;
		if (rtype(i->to) == RSlot) {
			switch (rtype(i->arg[0])) {
			case RSlot:
			case RCon:
				die("unimplemented");
				break;
			default:
				assert(isreg(i->arg[0]));
				i->arg[1] = i->to;
				i->to = R;
				i->op = i->cls == Kw ? Ostorew : Ostorel;
				fixmem(&i->arg[1], fn, f);
				/* emit store directly: sb/sw base, data, 0 */
				{
					Ref data = i->arg[0];
					Ref addr = i->arg[1];
					if (rtype(addr) == RTmp) {
						assert(isreg(addr));
						fprintf(f, "\tsw %s, %s, 0\n",
							rname[addr.val],
							rname[data.val]);
					} else if (rtype(addr) == RSlot) {
						/* 寄存器 -> 栈槽：直接存进槽里。
						 * ⚠ 原代码是 `lw t0, sp, off; sw t0, data, 0`
						 * —— 那是把槽内容当**地址**、再往那个地址存，
						 * 对"槽里放的就是值"完全错。踩过的现象：一个
						 * `stat |= 1` 的局部量，写用一条路径、读用另一条，
						 * 更新丢失（banner 明明读到了 WHO_AM_I=0x68，
						 * 却打印"失败"）。 */
						int off = slot(addr, fn);
						fprintf(f, "\tsw s0, %s, %d\n",
							rname[data.val], off);
					} else {
						Con *pc = &fn->con[addr.val];
						if (pc->type == CAddr) {
							/* 同 Ostore：具名全局的直接存。 */
							loadaddr(pc, "gp", f);
							fprintf(f, "\tsw gp, %s, 0\n",
								rname[data.val]);
						} else {
							die("invalid store addr");
						}
					}
				}
				break;
			}
			break;
		}
		assert(isreg(i->to));
		switch (rtype(i->arg[0])) {
		case RCon:
			loadcon(&fn->con[i->arg[0].val],
				i->to.val, i->cls, f);
			break;
		case RSlot:
			/* 从栈槽把值取到寄存器 = 一条 lw。
			 *
			 * ⚠ 这里**不能**走"改成 Oload 再 goto Table"那条路：
			 *   omap 表里只有 add/sub/mul/and/copy… **没有任何 load 条目**
			 *   （load 是在 case Oload 里单独发的），所以那条路必然
			 *   die("no match for load(w)")。
			 *   症状是"只要 C 函数的局部变量溢出到栈槽就编不过"——
			 *   小的例子（usart 那几个）不会溢出，所以一直没暴露。
			 *
			 * 宽度：myrisc32 是 32 位，字/长都发 lw；原代码转成 Oload 之后
			 * 也是按 lw 发的，所以行为一致。 */
			fprintf(f, "\tlw %s, s0, %d\n",
				rname[i->to.val], slot(i->arg[0], fn));
			break;
		default:
			assert(isreg(i->arg[0]));
			goto Table;
		}
		break;
	case Onop:
		fprintf(f, "\tnop\n");
		break;
	case Oaddr:
		assert(rtype(i->arg[0]) == RSlot);
		rn = rname[i->to.val];
		s = slot(i->arg[0], fn);
		fprintf(f, "\taddi %s, s0, %"PRId64"\n", rn, s);
		break;
	case Ocall:
		switch (rtype(i->arg[0])) {
		case RCon:
			con = &fn->con[i->arg[0].val];
			if (con->type != CAddr
			|| con->sym.type != SGlo
			|| con->bits.i)
				goto Invalid;
			fprintf(f, "\tjal ra, r0, @%s\n",
				str(con->sym.id));
			break;
		case RTmp:
			emitf("jalr ra, %0, 0", i, fn, f);
			break;
		default:
		Invalid:
			die("invalid call argument");
		}
		break;
	case Osalloc:
		{
			Ref r = i->arg[0];
			switch (rtype(r)) {
			case RCon:
				assert(fn->con[r.val].type == CBits);
				fprintf(f, "\tsubi sp, sp, %d\n", (int)fn->con[r.val].bits.i);
				break;
			case RTmp:
				emitf("sub sp, sp, %0", i, fn, f);
				break;
			default:
				die("invalid alloca size");
			}
			if (!req(i->to, R))
				emitf("mv %=, sp", i, fn, f);
			break;
		}
	case Oreqz:
		{
			/* reqz rd, rs: rd = (rs == 0) ? 1 : 0
			 * MyRISC-32 cmpu tests != 0, not == 0.  Use sub+addi
			 * to invert:  rd = 0 - cmpu(rs, r0) + 1
			 *   cmpu(rs, r0) = (rs != 0) ? 1 : 0
			 *   sub t, r0, t   → (rs==0) ? 0 : -1
			 *   addi rd, t, 1  → (rs==0) ? 1 : 0
			 */
			Ref rs = i->arg[0];
			assert(isreg(rs));
			/* 暂存用 gp：t0 是可分配的，可能正存着活值 */
			fprintf(f, "\tcmpu %s, %s, r0\n", rname[GP], rname[rs.val]);
			fprintf(f, "\tsub %s, r0, %s\n", rname[GP], rname[GP]);
			fprintf(f, "\taddi %s, %s, 1\n",
				rname[i->to.val], rname[GP]);
			break;
		}
	case Ovastart:
		/* Lowered in abi.c — never reached. */
		break;
	case Obarrier:
		break;
	case Oinlineasm: {
		Ref r = i->arg[0];
		Con *c = &fn->con[r.val];
		char *p;
		assert(c->type == CStr);
		for (p = c->bits.str; *p; p++) {
			if (*p == '\\' && *(p+1) == 'n') {
				fputc('\n', f);
				p++;
			} else {
				fputc(*p, f);
			}
		}
		fputc('\n', f);
		break;
	}
	case Odbgloc:
		emitdbgloc(i->arg[0].val, i->arg[1].val, f);
		break;
	case Oextsw:
	case Oextuw:
		/* 32 位目标上"扩展到 32 位"是恒等操作，但**绝不能什么都不发**。
		 *
		 * 这条指令仍然定义 `to`、使用 `arg0`；寄存器分配器就是按这个
		 * 数据流给它们分配寄存器的。不发指令 = `to` 那个寄存器**从来没被
		 * 写过**，后续使用者读到的是垃圾（而且往往被分配成跟别的活值
		 * 同一个寄存器，于是"看起来是那个值"）。踩过：C 里 `a[i]` 的
		 * `i` 是 int、地址计算要 long，正好走 extuw，结果下标被算成
		 * 源数据常量。 */
		emitf("mv %=, %0", i, fn, f);
		break;
	case Oextsb:
		/* 8→32 符号扩展。以前合成的是 `and 0xFF`（零扩展），对
		 * 0x80..0xFF 是错的；而且 RTL 的 lb 也是零扩展，signed char
		 * 必须在这里补符号位。 */
		assert(isreg(i->to));
		emit_sext8(rname[i->to.val], f);
		break;
	case Oextub:
		emitf("li gp, 0xFF", i, fn, f);
		emitf("and %=, %0, gp", i, fn, f);
		break;
	case Oextsh:
		/* 16→32 符号扩展（原实现 shli+shri 是零扩展，已修） */
		assert(isreg(i->to));
		emit_sext16(rname[i->to.val], f);
		break;
	case Oextuh:
		/* 同样没有 `andi ...,0xFFFF`。注意 `li t0, 0xFFFF` 会被 addi 按
		 * 16 位**符号扩展**成 -1（掩码失效），所以先取 -1 再逻辑右移 16
		 * 得到 0x0000FFFF。 */
		emitf("li gp, -1", i, fn, f);
		emitf("shri gp, gp, 16", i, fn, f);
		emitf("and %=, %0, gp", i, fn, f);
		break;
	}
}

/* ⚠ 这里**不再**生成 crt0（以前在"每次调用的第一个函数"前面插一份 `_start`）。
 *
 * 为什么搬走
 * ----------
 *   crt0 是"要产出一个可执行文件"那一步的事，不是**每个翻译单元**的事。
 *   放在这里的后果是：一个 C 程序拆成 N 个 .c 编译，就会有 N 份 `_start`
 *   （还都带 `.globl`），链接器 ldcore.c 的 check_duplicate_globals() 直接报
 *      错误：符号 '_start' 在 'a.mo' 与 'b.mo' 里重复定义
 *   后来靠"给非主 TU 设 MYRISC32_CRT0= 空串"绕过去 —— 那只是把这个概念错误
 *   推给调用方补。
 *
 * 现在归谁
 * --------
 *   模板本来就是一份普通汇编（myrisc32/crt0.s），现在由**要出可执行文件的那
 *   一步**当输入传进去，和别的 .s 一视同仁：
 *
 *       单文件直出：  as -i crt0.s -i prog.asm -o prog.hex -f hex
 *       多目标链接：  as -c -i crt0.s      -o crt0.mo
 *                     as -c -i prog.asm    -o prog.mo
 *                     ld -o prog.hex -f hex crt0.mo prog.mo    ← crt0.mo 必须排第一
 *
 *   于是没有环境变量、没有特判、没有空文件；汇编器和链接器一行都不用改
 *   （它们本来就支持"多输入、顺序即段序"）。`_start` 在谁手里，一眼看得出。
 *
 *   ⚠ 顺序仍然是硬要求：复位向量硬连线到 0，段基址按命令行顺序分配。
 */

void
myrisc32_emitfn(Fn *fn, FILE *f)
{
	static int id0;
	int lbl, neg, off, frame, vsave, *pr, r;
	Blk *b, *s;
	Ins *i;

	/* 函数标签。
	 *
	 * ⚠ `.globl` 这一行是**跨 .o 链接能不能用的开关**，不是可有可无的装饰。
	 *
	 *   本后端在这条路径上手写标签，原来漏了它（原注释就是 "no .globl"）。
	 *   代价不是"符号表小一点"，而是**多目标文件链接直接不可用**：
	 *   链接器的可见性规则是"本 .o 的符号全可见，别人的只认 global"
	 *   （tools/assembler/src/ldcore.c 的 find_symbol），所以
	 *   "C 里定义、汇编里引用"的函数，在汇编那个 .o 看来是未定义符号，
	 *   链接报 `错误：xxx.mo:N 未定义符号 'foo'`。
	 *
	 *   分流依据 `fn->lnk.export`：cproc 对非 static 函数发 `export`
	 *   （cproc/qbe.c: `if (global) puts("export")`），static 函数不发。
	 *   所以 static 仍然是 local —— 两个 .o 里同名的 static 辅助函数不会在
	 *   链接期撞成"符号重复定义"（ldcore.c 的 check_duplicate_globals 只查 global）。
	 *
	 *   对照：数据定义走 qbe 核心的通用 emitlnk()，那里一直有
	 *   `if (l->export) fprintf(f, ".globl ...")`（qbe-1.2/emit.c:55）。
	 *   函数这条路径是自己写的，把同样的逻辑复制过来即可。 */
	fputs(".text\n", f);
	fputs("\t.align 4\n", f);
	if (fn->lnk.export)
		fprintf(f, "\t.globl %s\n", fn->name);
	fprintf(f, "%s:\n", fn->name);

	/* frame layout (sp→ after allocation):
	 *   [sp+0..15]:   vararg save a0..a3 (if vararg)
	 *   [sp+16..19]:  saved s0
	 *   [sp+20..23]:  saved ra
	 *   [sp+24..]:    callee-save regs (s1..s3) / spill slots
	 *   [top-8..top-1]: a2,a3 spill copies (for va_list contiguity)
	 *   [top+0..]:    caller's stack arguments
	 *   s0 = sp + vsave
	 */
	vsave = fn->vararg ? 16 : 0;  /* vararg area at bottom */

	frame = vsave + 8 + 4 * fn->slot;  /* s0, ra, spill slots */
	if (fn->vararg)
		frame += 8;  /* vararg spill area at top */
	for (pr = myrisc32_rclob; *pr >= 0; pr++)
		if (fn->reg & BIT(*pr))
			frame += 4;
	frame = (frame + 3) & ~3;

	/* allocate full frame at once */
	fprintf(f, "\taddi sp, sp, -%d\n", frame);

	/* vararg: save a0..a3 */
	if (fn->vararg)
		for (r = A0; r <= A3; r++)
			fprintf(f, "\tsw sp, %s, %d\n",
				rname[r], 4 * (r - A0));

	/* save s0 (FP) and ra */
	fprintf(f, "\tsw sp, s0, %d\n", vsave);
	fprintf(f, "\tsw sp, ra, %d\n", vsave + 4);
	/* ⚠ s0 必须指向**帧顶**，不是帧底。
	 *
	 * QBE 的槽位偏移（slot()）是相对帧顶的**负数**：slot s ∈ [0,nslot)
	 * 落在 [s0-4*nslot, s0-4]。原代码 `addi s0, sp, vsave` 把 s0 设成了
	 * 帧底，于是**每一个溢出到栈槽的局部量都落在已分配帧之外**（比 sp 还低），
	 * 被调函数一压栈就把它踩掉 —— 症状是"局部变量一多（要溢出）就算错"：
	 * 实测一个三重循环 + 几个 char 的 C 程序，IDR 读成常数 0、循环下标
	 * 打印成 2048。dma_e2e.c 那种"全 int、变量刚好都留在寄存器里"的程序
	 * 不会溢出，所以一直没暴露。
	 * amd64 后端的 rbp 就是帧顶（`movq %rsp,%rbp` 在 `subq $frame,%rsp` 之前）。
	 * 变参函数帧顶另有 8 字节 a2/a3 spill 区，所以再往下让 8。 */
	fprintf(f, "\taddi s0, sp, %d\n", frame - (fn->vararg ? 8 : 0));

	/* callee-save regs */
	for (pr = myrisc32_rclob, off = vsave + 8; *pr >= 0; pr++) {
		if (fn->reg & BIT(*pr)) {
			fprintf(f, "\tsw sp, %s, %d\n",
				rname[*pr], off);
			off += 4;
		}
	}

	/* vararg: copy saved a2,a3 to spill area at top of frame so that
	 * they are contiguous with the caller's stack args, enabling a
	 * simple single-pointer va_list walk. */
	if (fn->vararg) {
		fprintf(f, "\tlw t0, sp, %d\n", 8);  /* saved a2 */
		fprintf(f, "\tsw sp, t0, %d\n", frame - 8);
		fprintf(f, "\tlw t0, sp, %d\n", 12); /* saved a3 */
		fprintf(f, "\tsw sp, t0, %d\n", frame - 4);
	}



	for (lbl = 0, b = fn->start; b; b = b->link) {
		if (lbl || b->npred > 1)
			fprintf(f, "_L%d:\n", id0 + b->id);
		for (i = b->ins; i != &b->ins[b->nins]; i++)
			emitins(i, fn, f);
		lbl = 1;
		switch (b->jmp.type) {
		case Jhlt:
			fprintf(f, "\tebreak\n");
			break;
		case Jret0:
			/* restore callee-save regs */
			for (pr = myrisc32_rclob, off = vsave + 8; *pr >= 0; pr++) {
				if (fn->reg & BIT(*pr)) {
					fprintf(f, "\tlw %s, sp, %d\n",
						rname[*pr], off);
					off += 4;
				}
			}
			/* restore ra, s0 from sp */
			fprintf(f,
				"\tlw ra, sp, %d\n"
				"\tlw s0, sp, %d\n"
				"\taddi sp, sp, %d\n"
				"\tjalr r0, ra, 0\n",
				vsave + 4, vsave, frame);
			break;
		case Jjmp:
		Jmp:
			if (b->s1 != b->link)
				fprintf(f, "\tjal r0, r0, @_L%d\n", id0 + b->s1->id);
			else
				lbl = 0;
			break;
		case Jjnz:
			/* 条件可能是常数（`jnz 0` / `jnz 1`）。qbe 的
			 * 简化没有全折掉，而 fixarg 不保证把 RCon 物化成
			 * 寄存器 —— 这里直接按常数值选分支目标，再复用
			 * 上面的 Jmp 逻辑（目标就是下一条时连 jal 都不发）。 */
			if (rtype(b->jmp.arg) == RCon) {
				Con *c = &fn->con[b->jmp.arg.val];
				assert(c->type == CBits);
				b->s1 = c->bits.i ? b->s1 : b->s2;
				goto Jmp;
			}
			{
				char *creg;
				if (rtype(b->jmp.arg) == RSlot) {
					/* 条件在栈槽里（qbe 简化后可能留下）。
					 * 用 gp（RGLOB，分配器不分配）中转一次。 */
					fprintf(f, "\tlw gp, s0, %"PRId64 "\n",
						slot(b->jmp.arg, fn));
					creg = "gp";
				} else {
					assert(isreg(b->jmp.arg));
					creg = rname[b->jmp.arg.val];
				}
				neg = 0;
				if (b->link == b->s2) {
					s = b->s1;
					b->s1 = b->s2;
					b->s2 = s;
					neg = 1;
				}
				fprintf(f,
					"\tb%s %s, r0, @_L%d\n",
					neg ? "neq" : "eq",
					creg,
					id0 + b->s2->id);
			}
			goto Jmp;
		}
	}
	id0 += fn->nblk;
}

void
myrisc32_emitfin(FILE *f)
{
	(void)f;
}
