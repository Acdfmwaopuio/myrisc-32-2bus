
.org 0x00000000
	.globl _start
_start:
    lui   r1, 0x0800               // r1 = 0x0080_0000（SDRAM 窗口基址）
    jalr  zero, r1, 0              // PC = r1；rd=zero，不需要返回地址
