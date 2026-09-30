#include "all.h"

/* the MyRISC-32 ABI (32-bit, all-stack vararg) */

typedef struct Class Class;
typedef struct Insl Insl;
typedef struct Params Params;

enum {
	Cstk = 1,  /* pass on the stack */
};

struct Class {
	char cls;
	char reg;
	char stk;
};

struct Insl {
	Ins i;
	Insl *link;
};

struct Params {
	int ngp;
	int stk;  /* stack offset for varargs */
};

static int gpreg[4] = {A0, A1, A2, A3};

/* layout of call's second argument (RCall)
 *
 *  31   12     8    4  2  0
 *  |0.00|xxxx|xxxx|xx|xx|
 *        |    |    |  |  ` gp regs returned (0..2)
 *        |    |    ` gp regs passed     (0..8)
 *        ` fp regs passed              (0..8) (unused)
 */

bits
myrisc32_retregs(Ref r, int p[2])
{
	assert(rtype(r) == RCall);
	if (p) {
		p[0] = r.val & 3;
		p[1] = 0;
	}
	return BIT(A0);
}

bits
myrisc32_argregs(Ref r, int p[2])
{
	bits b;
	int ngp;

	assert(rtype(r) == RCall);
	ngp = (r.val >> 4) & 15;
	if (p) {
		p[0] = ngp;
		p[1] = 0;
	}
	b = 0;
	while (ngp--)
		b |= BIT(A0 + ngp);
	return b;
}

static int
argsclass(Ins *i0, Ins *i1, Class *carg, int is_vararg)
{
	int ngp, vararg, *gp;
	Class *c;
	Ins *i;

	gp = gpreg;
	ngp = 4;
	vararg = is_vararg;

	for (i = i0, c = carg; i < i1; i++, c++) {
		c->cls = i->cls;
		c->stk = 0;
		switch (i->op) {
		case Opar:
		case Oarg:
			if (ngp > 0) {
				ngp--;
				c->reg = *gp++;
			} else {
				c->stk = 1;
			}
			break;
		case Oargv:
			vararg = 1;
			break;
		default:
			die("unreachable");
		}
	}

	if (vararg)
		ngp = 0;

	return (gp - gpreg) << 4;
}

static void
selret(Blk *b, Fn *fn)
{
	int j, k;
	Ref r;

	(void)fn;
	j = b->jmp.type;

	if (!isret(j) || j == Jret0)
		return;

	r = b->jmp.arg;
	b->jmp.type = Jret0;

	k = j - Jretw;
	emit(Ocopy, k, TMP(A0), r, R);
	b->jmp.arg = CALL(1);
}

static void
selcall(Fn *fn, Ins *i0, Ins *i1, Insl **ilp)
{
	Ins *i;
	Class *ca, *c;
	int k, cty;
	uint64_t stk, off;
	Ref r, r1;

	(void)ilp;
	ca = alloc((i1 - i0) * sizeof ca[0]);
	cty = argsclass(i0, i1, ca, 0);

	/* count stack arguments */
	stk = 0;
	for (i = i0, c = ca; i < i1; i++, c++) {
		if (i->op == Oargv)
			continue;
		if (c->stk)
			stk += 4;
	}
	stk = (stk + 3) & ~3;  /* 4-byte alignment */
	if (stk)
		emit(Osalloc, Kl, R, getcon(-stk, fn), R);

	/* return value */
	k = i1->cls;
	emit(Ocopy, k, i1->to, TMP(A0), R);
	cty |= 1;  /* 1 GP register returned */

	emit(Ocall, 0, R, i1->arg[0], CALL(cty));

	/* move register arguments */
	for (i = i0, c = ca; i < i1; i++, c++) {
		if (i->op == Oargv || c->stk)
			continue;
		emit(Ocopy, c->cls, TMP(c->reg), i->arg[0], R);
	}

	if (!stk)
		return;

	/* populate the stack arguments */
	off = 0;
	r = newtmp("abi", Kl, fn);
	for (i = i0, c = ca; i < i1; i++, c++) {
		if (i->op == Oargv || !c->stk)
			continue;
		r1 = newtmp("abi", Kl, fn);
		emit(Ostorew + ((c->cls == Kl) ? 1 : 0), Kw, R, i->arg[0], r1);
		emit(Oadd, Kl, r1, r, getcon(off, fn));
		off += 4;
	}
	emit(Osalloc, Kl, r, getcon(stk, fn), R);
}

static Params
selpar(Fn *fn, Ins *i0, Ins *i1)
{
	Class *ca, *c;
	Ins *i;
	int s, cty;

	ca = alloc((i1 - i0) * sizeof ca[0]);
	curi = &insb[NIns];

	if (fn->vararg) {
		/* Vararg: prologue saves a0-a3 at sp+0..sp+15. */
		cty = argsclass(i0, i1, ca, 1);
		fn->reg = myrisc32_argregs(CALL(cty), 0);
		fn->ngp = (cty >> 4) & 15;
		int param_ofs = 0;
		for (i = i0, c = ca; i < i1; i++, c++) {
			if (c->stk) {
				Ref tmp = newtmp("abi", Kl, fn);
				emit(Oload, c->cls, i->to, tmp, R);
				emit(Oadd, Kl, tmp, TMP(SP), getcon(param_ofs, fn));
				param_ofs += 4;
			} else {
				emit(Ocopy, c->cls, i->to, TMP(c->reg), R);
			}
		}
		return (Params){
			.stk = 0,
			.ngp = (cty >> 4) & 15,
		};
	}

	cty = argsclass(i0, i1, ca, 0);
	fn->reg = myrisc32_argregs(CALL(cty), 0);

	s = 2;  /* saved S0 (fp) and RA */
	for (i = i0, c = ca; i < i1; i++, c++) {
		if (c->stk) {
			emit(Oload, c->cls, i->to, SLOT(-s), R);
			s++;
		} else {
			emit(Ocopy, c->cls, i->to, TMP(c->reg), R);
		}
	}

	return (Params){
		.stk = s,
		.ngp = (cty >> 4) & 15,
	};
}

static void
selvaarg(Fn *fn, Ins *i)
{
	Ref loc, newloc;

	loc = newtmp("abi", Kl, fn);
	newloc = newtmp("abi", Kl, fn);
	emit(Ostorel, Kw, R, newloc, i->arg[0]);
	emit(Oadd, Kl, newloc, loc, getcon(4, fn));
	emit(Oload, i->cls, i->to, loc, R);
	emit(Oload, Kl, loc, i->arg[0], R);
}

void
myrisc32_abi(Fn *fn)
{
	Blk *b;
	Ins *i, *i0, *ip;
	Insl *il;
	int n;

	for (b = fn->start; b; b = b->link)
		b->visit = 0;

	/* lower parameters */
	for (b = fn->start, i = b->ins; i < &b->ins[b->nins]; i++)
		if (!ispar(i->op))
			break;
	Params fn_params = selpar(fn, b->ins, i);
	n = b->nins - (i - b->ins) + (&insb[NIns] - curi);
	i0 = alloc(n * sizeof(Ins));
	ip = icpy(ip = i0, curi, &insb[NIns] - curi);
	ip = icpy(ip, i, &b->ins[b->nins] - i);
	b->nins = n;
	b->ins = i0;

	/* lower calls, returns, and vararg instructions */
	il = 0;
	b = fn->start;
	do {
		if (!(b = b->link))
			b = fn->start;  /* do it last */
		if (b->visit)
			continue;
		curi = &insb[NIns];
		selret(b, fn);
		for (i = &b->ins[b->nins]; i != b->ins;)
			switch ((--i)->op) {
			default:
				emiti(*i);
				break;
			case Ocall:
				for (i0 = i; i0 > b->ins; i0--)
					if (!isarg((i0 - 1)->op))
						break;
				selcall(fn, i0, i, &il);
				i = i0;
				break;
			case Ovastart: {
				/* Lower: ap = sp + (vararg_spill_area_start).
				 * The frame layout has the vararg spill area at the top
				 * (caller's stack side), placed by emitfn copying saved
				 * a2,a3 to sp[frame-8] and sp[frame-4].
				 * The va_list must point to the first spill slot which is
				 * at sp + (vsave + 8 + 4*est_slot + callee_sz).
				 * Count alloc4/8 slots since isel hasn't run yet (fn->slot=0). */
				int est_slot = 0;
				Blk *b;
				Ins *it;
				for (b = fn->start; b; b = b->link)
					for (it = b->ins; it < &b->ins[b->nins]; it++)
						if (INRANGE(it->op, Oalloc, Oalloc1))
							est_slot += (4 << (it->op - Oalloc)) / 4;
				int vsave = 16;
				int callee_sz = 0;
				int *pr;
				for (pr = myrisc32_rclob; *pr >= 0; pr++)
					if (fn->reg & BIT(*pr))
						callee_sz += 4;
				int offset = vsave + 8 + 4 * est_slot + callee_sz;
				Ref rsave = newtmp("abi", Kl, fn);
				Ref ap = i->arg[0];
				emit(Ostorel, Kw, R, rsave, ap);
				emit(Oadd, Kl, rsave, TMP(SP),
					getcon(offset, fn));
				break;
			}
			case Ovaarg:
				selvaarg(fn, i);
				break;
			case Oarg:
			case Oargc:
				die("unreachable");
			}
		if (b == fn->start)
			for (; il; il = il->link)
				emiti(il->i);
		b->nins = &insb[NIns] - curi;
		idup(&b->ins, curi, b->nins);
	} while (b != fn->start);

	if (debug['A']) {
		fprintf(stderr, "\n> After ABI lowering:\n");
		printfn(fn, stderr);
	}
}
