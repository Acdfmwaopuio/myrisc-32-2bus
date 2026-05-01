	.org 0x00
main:
	addi r1, r0, 0x1 
	shli r2, r1, 0x1 //r2=r1<<1=0b10
	shri r3, r2, 0x1 //r3=r2>>1=0b1
	subi r4, r0, 0b1 //r4= -1
	sub r1, r2, r4 //r1=2-(-1)=3
