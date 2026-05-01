	.org 0b0 //comment 
main:
	beq r0, r0, 0x1234
	/*
	multiline
	comment
	*/
	.org 0x1234
subr:
	lw r2, r1, 0x1919
	sw r3, r2, 0x1145
