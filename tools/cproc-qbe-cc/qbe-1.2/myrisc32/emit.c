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
	{ Ocall,   Kw, "jalr %0" },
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
			fputs("t0", f);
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
	if (c->bits.i)
		fprintf(f, "\tlui %s, %#"PRIx64"\n"
			"\taddi %s, %s, %d\n",
			rn,
			((uint64_t)c->bits.i >> 12) & 0xFFFFF,
			rn, rn,
			(int)(c->bits.i & 0xFFF));
	else
		fprintf(f, "\tlui %s, %s\n"
			"\taddi %s, %s, %s\n",
			rn, str(c->sym.id),
			rn, rn, str(c->sym.id));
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
			fprintf(f, "\tli t0, %"PRId64"\n", s);
			fprintf(f, "\tadd t0, s0, t0\n");
			*pr = TMP(T0);
		}
	}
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
			loadcon(con, T0, i->cls, f);
			i->arg[1] = TMP(T0);
		}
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
			/* Direct store to stack slot (no double indirection) */
			int off = slot(addr, fn);
			fprintf(f, "\t%s sp, %s, %d\n",
				i->op == Ostoreb ? "sb" : "sw",
				rname[data.val], off);
		} else {
			Con *pc = &fn->con[addr.val];
			if (pc->type == CAddr) {
				emitaddr(pc, f);
				fprintf(f, ", t0");
				fprintf(f, "\n\t%s t0, %s, 0\n",
					i->op == Ostoreb ? "sb" : "sw",
					rname[data.val]);
			} else {
				die("invalid store address");
			}
		}
		break;
	}
	case Oloadsw:
	case Oloaduw:
	case Oloadsb:
	case Oloadub:
	case Oload:
	{
		/* Load: lb/lw rd(dest), rs1(base), imm16 */
		Ref addr = i->arg[0];
		assert(isreg(i->to));
		if (rtype(addr) == RTmp) {
			assert(isreg(addr));
			fprintf(f, "\t%s %s, %s, 0\n",
				i->op == Oloadsb || i->op == Oloadub ? "lb" : "lw",
				rname[i->to.val],
				rname[addr.val]);
		} else if (rtype(addr) == RSlot) {
			int off = slot(addr, fn);
			fprintf(f, "\t%s %s, sp, %d\n",
				i->op == Oloadsb || i->op == Oloadub ? "lb" : "lw",
				rname[i->to.val], off);
		} else {
			Con *pc = &fn->con[addr.val];
			if (pc->type == CAddr) {
				emitaddr(pc, f);
				fprintf(f, ", t0");
				fprintf(f, "\n\t%s t0, %s, 0\n",
					i->op == Oloadsb || i->op == Oloadub ? "lb" : "lw",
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
						int off = slot(addr, fn);
						fprintf(f, "\tlw t0, sp, %d\n", off);
						fprintf(f, "\tsw t0, %s, 0\n",
							rname[data.val]);
					} else {
						Con *pc = &fn->con[addr.val];
						if (pc->type == CAddr) {
							emitaddr(pc, f);
							fprintf(f, ", t0");
							fprintf(f, "\n\tsw t0, %s, 0\n",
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
			fprintf(f, "\tlw %s, sp, %d\n",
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
			fprintf(f, "\tcmpu %s, %s, r0\n", rname[T0], rname[rs.val]);
			fprintf(f, "\tsub %s, r0, %s\n", rname[T0], rname[T0]);
			fprintf(f, "\taddi %s, %s, 1\n",
				rname[i->to.val], rname[T0]);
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
		/* lb + sign extension: andi rd, rs, 0xFF */
		emitf("andi %=, %0, 0xFF", i, fn, f);
		break;
	case Oextub:
		emitf("andi %=, %0, 0xFF", i, fn, f);
		break;
	case Oextsh:
		/* shli rd, rs, 16 + shri rd, rd, 16 */
		emitf("shli %=, %0, 16", i, fn, f);
		emitf("shri %=, %=, 16", i, fn, f);
		break;
	case Oextuh:
		emitf("andi %=, %0, 0xFFFF", i, fn, f);
		break;
	}
}

/* crt0：设置栈顶 + 跳 main。
 *
 * **刻意不硬编码**：栈顶是**内存图的属性**，不是编译器的属性。优先从模板文件
 * 读（环境变量 MYRISC32_CRT0 指定路径），于是改内存图只要改那个 .s 文件 ——
 * 不用改 C 源码、也不用重编 qbe。随源码一起入库的模板在 myrisc32/crt0.s。
 *
 * 设了环境变量却打不开 -> **直接报错**，不静默退回内置默认值：静默退回正是
 * 这几天反复踩的那类 bug（配置写错了，程序还是"能跑"，只是全错，很难查）。
 */
static void
emit_crt0(FILE *f)
{
	char *path = getenv("MYRISC32_CRT0");
	FILE *t;
	int c;

	if (path && *path) {
		t = fopen(path, "r");
		if (!t)
			err("MYRISC32_CRT0=%s: cannot open", path);
		while ((c = fgetc(t)) != EOF)
			fputc(c, f);
		if (ferror(t))
			err("MYRISC32_CRT0=%s: read error", path);
		fclose(t);
		return;
	}

	/* 没设环境变量时的内置兜底。内容与 myrisc32/crt0.s 一致；仓库里的构建
	 * 都会设 MYRISC32_CRT0（见 test-instr/autotest/run_dma_c.sh 与根 Makefile
	 * 的 full_c_compile），所以**以那个文件为准**，这里只是让 qbe 单独跑时
	 * 也能出一个能用的程序。 */
	fputs(".text\n", f);
	fputs("\t.align 4\n", f);
	fputs("_start:\n", f);
	fputs("\tlui sp, 0x4\n", f);	/* sp = 0x4000 = block0 顶端 */
	fputs("\tlui ra, main\n", f);
	fputs("\taddi ra, ra, main\n", f);
	fputs("\tjalr zero, ra, 0\n", f);
	fputs("\n", f);
}

static int firstfunc = 1;

void
myrisc32_emitfn(Fn *fn, FILE *f)
{
	static int id0;
	int lbl, neg, off, frame, vsave, *pr, r;
	Blk *b, *s;
	Ins *i;

	if (firstfunc) {
		firstfunc = 0;
		emit_crt0(f);
	}

	/* function label — no .globl, no .balign */
	fputs(".text\n", f);
	fputs("\t.align 4\n", f);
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
	fprintf(f, "\taddi s0, sp, %d\n", vsave);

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
			neg = 0;
			if (b->link == b->s2) {
				s = b->s1;
				b->s1 = b->s2;
				b->s2 = s;
				neg = 1;
			}
			assert(isreg(b->jmp.arg));
			fprintf(f,
				"\tb%s %s, r0, @_L%d\n",
				neg ? "neq" : "eq",
				rname[b->jmp.arg.val],
				id0 + b->s2->id);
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
