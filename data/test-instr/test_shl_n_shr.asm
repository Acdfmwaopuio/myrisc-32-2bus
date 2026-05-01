	.org 0x00
main:
	addi r1, r0, 0x1
	addi r2, r0, 0x2
	shl r3, r1, r2
	shl r4, r2, r1
	shr r5, r1, r2
	shr r6, r2, r1
