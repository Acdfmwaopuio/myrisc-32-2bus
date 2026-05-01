	.org 0x00
main:
	addi r1, r0, 10
	beq r1, r0, @end
	addi r2, r0, 20
end:
	sw r1, r2, 0
