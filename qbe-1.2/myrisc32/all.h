#define QBE_TARG_MYRISC32
#include "../all.h"

typedef struct Myrisc32Op Myrisc32Op;

enum Myrisc32Reg {
	/* caller-save */
	A0 = RXX + 1, A1, A2, A3,
	T0, T1, T2, T3,

	/* callee-save */
	S0, S1, S2, S3,

	/* globally live */
	ZR, RA, SP, GP,

	NGPR = GP - A0 + 1,
	NGPS = T3 - A0 + 1,
	NCLR = S3 - S1 + 1,
};
MAKESURE(reg_not_tmp, S3 < (int)Tmp0);

struct Myrisc32Op {
	char imm;
};

/* targ.c */
extern int myrisc32_rsave[];
extern int myrisc32_rclob[];
extern Myrisc32Op myrisc32_op[];

/* abi.c */
bits myrisc32_retregs(Ref, int[2]);
bits myrisc32_argregs(Ref, int[2]);
void myrisc32_abi(Fn *);

/* isel.c */
void myrisc32_isel(Fn *);

/* emit.c */
void myrisc32_emitfn(Fn *, FILE *);
void myrisc32_emitfin(FILE *);
