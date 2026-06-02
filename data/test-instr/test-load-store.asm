	.org 0
	li r1, 0x12
	sb zero, r1, 0x34
	lb r1, zero, 0x34
	addi r1, r1, 0
	.org 0x34
	.word 114
