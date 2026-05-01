	/*
head:r1 ptr:r2 val:r3 (ptr - head):r4 (const)10:r5
	int *head = (int*)0x40, *ptr = head, val = 0;
	while(ptr - head != 10)
	{
		*ptr = val;
		ptr++;
		val++;
	}
	*/
	.org 0
main:
	addi r1, r0, 0x40
	addi r2, r1, 0
	addi r5, r0, 10

loop:
	beq r5, r5, 0
end:	
