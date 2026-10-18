#ifndef HANDWR_STDINT_H
#define HANDWR_STDINT_H

/* MyRISC-32 的定宽整数类型（cproc/qbe 后端实际宽度，见 doc/abi.md）
 *
 *   char  8 bit —— 注意 **plain char 是无符号**（ABI 规定），有符号用 int8_t
 *   short 16 bit
 *   int   32 bit（long / 指针也是 32 bit）
 *
 * 8/16 位这两行 2026-10 才补上：以前 ISA 没有有符号字节/半字加载
 * （lb / lh / lhu）和半字写（sh），编译器只能用移位合成，类型给了也没意义。
 * 现在 microcode 直接出这些指令（doc/abi.md 的指令表），qbe 后端的
 * loadsh/loaduh/loadsb/storeh/extsh/extsb 也都落到硬件上，所以可以放心用。
 */
typedef signed char	int8_t;
typedef unsigned char	uint8_t;
typedef short		int16_t;
typedef unsigned short	uint16_t;
typedef int		int32_t;
typedef unsigned int	uint32_t;

#endif
