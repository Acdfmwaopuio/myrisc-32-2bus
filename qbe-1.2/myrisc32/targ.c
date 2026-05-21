#include "all.h"

Myrisc32Op myrisc32_op[NOp] = {
#define O(op, t, x) [O##op] =
#define V(imm) { imm },
#include "../ops.h"
#undef O
#undef V
	/* override: MyRISC-32 cmp/cmpu are R-type only, no I-type variant */
	/* [Ocsltl].imm = 0, — redundant, default is 0 */
	/* [Ocultl].imm = 0, — redundant, default is 0 */
	/* [Oreqz].imm = 0,  — redundant, default is 0 */
	/* [Ornez].imm = 0,  — redundant, default is 0 */
	/* salloc: emit supports subi for constants */
	[Osalloc].imm = 1,
};

int myrisc32_rsave[] = {
	A0, A1, A2, A3,
	T0, T1, T2, T3,
	-1
};
int myrisc32_rclob[] = {
	S1, S2, S3,
	-1
};

#define RGLOB (BIT(ZR) | BIT(RA) | BIT(SP) | BIT(GP) | BIT(S0))

static int
myrisc32_memargs(int op)
{
	(void)op;
	return 0;
}

Target T_myrisc32 = {
	.name = "myrisc32",
	.gpr0 = A0,
	.ngpr = NGPR,
	.fpr0 = 0,
	.nfpr = 0,
	.rglob = RGLOB,
	.nrglob = 5,
	.rsave = myrisc32_rsave,
	.nrsave = {NGPS, 0},
	.retregs = myrisc32_retregs,
	.argregs = myrisc32_argregs,
	.memargs = myrisc32_memargs,
	.abi0 = elimsb,
	.abi1 = myrisc32_abi,
	.isel = myrisc32_isel,
	.emitfn = myrisc32_emitfn,
	.emitfin = myrisc32_emitfin,
	.asloc = ".L",
};

MAKESURE(rsave_size_ok, sizeof myrisc32_rsave == (NGPS+1) * sizeof(int));
MAKESURE(rclob_size_ok, sizeof myrisc32_rclob == (3+1) * sizeof(int));
