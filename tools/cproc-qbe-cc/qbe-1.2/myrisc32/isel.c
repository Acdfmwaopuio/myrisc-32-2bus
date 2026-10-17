#include "all.h"

static int
memarg(Ref *r, int op, Ins *i)
{
	if (isload(op) || op == Ocall)
		return r == &i->arg[0];
	if (isstore(op))
		return r == &i->arg[1];
	return 0;
}

static int
immarg(Ref *r, int op, Ins *i)
{
	if (myrisc32_op[op].imm && r == &i->arg[1])
		return 1;
	/* salloc size lives in arg[0] but can be an immediate */
	if (op == Osalloc && r == &i->arg[0])
		return 1;
	return 0;
}

static void
fixarg(Ref *pr, int k, Ins *i, Fn *fn)
{
	Ref r0, r1;
	int s, op;
	Con *c;

	r0 = r1 = *pr;
	op = i ? i->op : Ocopy;
	switch (rtype(r0)) {
	case RCon:
		c = &fn->con[r0.val];
		if (c->type == CAddr && memarg(pr, op, i))
			break;
		if (c->type == CBits && immarg(pr, op, i))
		if (-32768 <= c->bits.i && c->bits.i < 32768)
			break;
		r1 = newtmp("isel", k, fn);
		emit(Ocopy, k, r1, r0, R);
		break;
	case RTmp:
		if (isreg(r0))
			break;
		s = fn->tmp[r0.val].slot;
		if (s != -1) {
			/* aggregate passed by value on
			 * stack, or fast local address,
			 * replace with slot if we can
			 */
			if (memarg(pr, op, i)) {
				r1 = SLOT(s);
				break;
			}
			r1 = newtmp("isel", k, fn);
			emit(Oaddr, k, r1, SLOT(s), R);
			break;
		}
		if (k == Kw && fn->tmp[r0.val].cls == Kl) {
			/* On 32-bit, Kl and Kw are both
			 * 32 bits wide. No extension needed.
			 */
			break;
		} else {
			assert(k == fn->tmp[r0.val].cls);
		}
		break;
	}
	*pr = r1;
}

static void
negate(Ref *pr, Fn *fn)
{
	Ref r;

	r = newtmp("isel", Kw, fn);
	emit(Oxor, Kw, *pr, r, getcon(1, fn));
	*pr = r;
}

static void
selcmp(Ins i, int k, int op, Fn *fn)
{
	Ins *icmp;
	Ref r;
	int sign, swap, neg;

	if (op >= NCmpI)
		err("myrisc32: no floating point");

	switch (op) {
	case Cieq:
		r = newtmp("isel", k, fn);
		emit(Oreqz, i.cls, i.to, r, R);
		emit(Oxor, k, r, i.arg[0], i.arg[1]);
		icmp = curi;
		fixarg(&icmp->arg[0], k, icmp, fn);
		fixarg(&icmp->arg[1], k, icmp, fn);
		return;
	case Cine:
		r = newtmp("isel", k, fn);
		emit(Ornez, i.cls, i.to, r, R);
		emit(Oxor, k, r, i.arg[0], i.arg[1]);
		icmp = curi;
		fixarg(&icmp->arg[0], k, icmp, fn);
		fixarg(&icmp->arg[1], k, icmp, fn);
		return;
	case Cisge: sign = 1, swap = 0, neg = 1; break;
	case Cisgt: sign = 1, swap = 1, neg = 0; break;
	case Cisle: sign = 1, swap = 1, neg = 1; break;
	case Cislt: sign = 1, swap = 0, neg = 0; break;
	case Ciuge: sign = 0, swap = 0, neg = 1; break;
	case Ciugt: sign = 0, swap = 1, neg = 0; break;
	case Ciule: sign = 0, swap = 1, neg = 1; break;
	case Ciult: sign = 0, swap = 0, neg = 0; break;
	default:
		assert(0 && "unknown comparison");
	}

	i.op = sign ? Ocsltl : Ocultl;
	if (swap) {
		r = i.arg[0];
		i.arg[0] = i.arg[1];
		i.arg[1] = r;
	}
	if (neg)
		negate(&i.to, fn);
	emiti(i);
	icmp = curi;
	fixarg(&icmp->arg[0], k, icmp, fn);
	fixarg(&icmp->arg[1], k, icmp, fn);
}

static void
sel(Ins i, Fn *fn)
{
	Ins *i0;
	int ck, cc;

	if (KBASE(i.cls) == 1)
		err("myrisc32: no floating point");

	switch (i.op) {
	case Odiv:
	case Orem:
		err("myrisc32: no signed div/rem");
	/* Osar 不在这里报错：ISA 没有算术右移，但 emit.c 能用
	 * shri/sub/shli/or 合成（目前只支持常数移位量）。 */
	}

	/* 强度削减：**乘以 2 的幂 → 一条左移**。
	 *
	 * 为什么非有不可：乘除单元在 rtl-design/alu.v:62 被
	 * `ifdef USE_MULDIV 整段裁掉，而**默认构建不带这个开关**（板级也一样），
	 * 此时 mulu 算出来是垃圾。而 C 里最常见的那处乘法就是**指针下标**：
	 * `a[i]`（int *）本质是"i 乘以 4"。
	 *
	 * 为什么放在这里、而不是 emit 阶段：emit 之前 fixarg() 已经把常量
	 * 物化成 `li t0, C` + 一个寄存器操作数了（见 ops.h 里 mul 的 V(0)），
	 * 那时候已经看不到"常量是几"，做不了幂次判断。
	 *
	 * 改成 Oshl 之后不需要任何新的 emit 代码 —— omap 里本来就有
	 * `{ Oshl, Ki, "shl %=, %0, %1" }`，而**移位器不受 USE_MULDIV 管**，
	 * 所以这一条是**零硬件代价**的。
	 *
	 * 覆盖不到的：乘/除以**非** 2 的幂（i*3、i*10…）仍然要 mulu/divu，
	 * 那种情况得给构建加 -D USE_MULDIV。 */
	if (i.op == Omul) {
		Ref rc, rx;
		rc = rx = R;
		if (rtype(i.arg[1]) == RCon) {		/* 常量一般在 arg[1] */
			rc = i.arg[1];
			rx = i.arg[0];
		} else if (rtype(i.arg[0]) == RCon) {	/* 但乘法可交换，两个都看 */
			rc = i.arg[0];
			rx = i.arg[1];
		}
		/* 注意判 rtype(rx)==RTmp，不是 isreg(rx)：
		 * util.c 的 isreg() 是 `rtype(r)==RTmp && r.val < Tmp0`，
		 * 只认**物理寄存器**；isel 阶段操作数还是临时（Tmp*），
		 * 用 isreg 会永远为假、这条削减静默失效。 */
		if (rtype(rx) == RTmp) {
			Con *c = &fn->con[rc.val];
			if (c->type == CBits) {
				int64_t k = c->bits.i, sh = 0;
				if (k >= 1 && (k & (k - 1)) == 0) {
					while (((int64_t)1 << sh) < k)
						sh = sh + 1;
					i.op = Oshl;
					i.arg[0] = rx;
					i.arg[1] = getcon(sh, fn);
				}
			}
		}
	}

	if (INRANGE(i.op, Oalloc, Oalloc1)) {
		i0 = curi - 1;
		salloc(i.to, i.arg[0], fn);
		fixarg(&i0->arg[0], Kl, i0, fn);
		return;
	}
	if (iscmp(i.op, &ck, &cc)) {
		selcmp(i, ck, cc, fn);
		return;
	}
	if (i.op == Oinlineasm) {
		emiti(i);
		return;
	}
	if (i.op != Onop) {
		emiti(i);
		i0 = curi; /* fixarg() can change curi */
		fixarg(&i0->arg[0], argcls(&i, 0), i0, fn);
		fixarg(&i0->arg[1], argcls(&i, 1), i0, fn);
	}
}

static void
seljmp(Blk *b, Fn *fn)
{
	if (b->jmp.type == Jjnz)
		fixarg(&b->jmp.arg, Kw, 0, fn);
}

void
myrisc32_isel(Fn *fn)
{
	Blk *b, **sb;
	Ins *i;
	Phi *p;
	uint n;
	int al;
	int64_t sz;

	/* assign slots to fast allocs */
	b = fn->start;
	/* specific to NAlign == 3 */ /* or change n=4 and sz /= 4 below */
	for (al=Oalloc, n=4; al<=Oalloc1; al++, n*=2)
		for (i=b->ins; i<&b->ins[b->nins]; i++)
			if (i->op == al) {
				if (rtype(i->arg[0]) != RCon)
					break;
				sz = fn->con[i->arg[0].val].bits.i;
				if (sz < 0 || sz >= INT_MAX-15)
					err("invalid alloc size %"PRId64, sz);
				sz = (sz + n-1) & -n;
				sz /= 4;
				if (sz > INT_MAX - fn->slot)
					die("alloc too large");
				fn->tmp[i->to.val].slot = fn->slot;
				fn->slot += sz;
				*i = (Ins){.op = Onop};
			}

	for (b=fn->start; b; b=b->link) {
		curi = &insb[NIns];
		for (sb=(Blk*[3]){b->s1, b->s2, 0}; *sb; sb++)
			for (p=(*sb)->phi; p; p=p->link) {
				for (n=0; p->blk[n] != b; n++)
					assert(n+1 < p->narg);
				fixarg(&p->arg[n], p->cls, 0, fn);
			}
		seljmp(b, fn);
		for (i=&b->ins[b->nins]; i!=b->ins;)
			sel(*--i, fn);
		b->nins = &insb[NIns] - curi;
		idup(&b->ins, curi, b->nins);
	}

	if (debug['I']) {
		fprintf(stderr, "\n> After instruction selection:\n");
		printfn(fn, stderr);
	}
}
