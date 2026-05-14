.text
	.align 4
_start:
	lui sp, 4
	addi sp, sp, 0
	jal ra, r0, @main

.text
	.align 4
print:
	addi sp, sp, -8
	sw sp, s0, 0
	sw sp, ra, 4
	addi s0, sp, 0
_L1:
	lb a2, a0, 0
	beq a2, r0, @_L3
	addi a0, a0, 1
	lui a3, 16
	addi a3, a3, 1024
	sb a3, a2, 0
	jal r0, r0, @_L1
_L3:
	lw ra, sp, 4
	lw s0, sp, 0
	addi sp, sp, 8
	jalr r0, ra, 0
/* end function print */

.data
.balign 1
.Lstring.3:
	.byte 104,101,108,108,111,32,119,111
	.byte 114,108,100,10,0
/* end data */

.text
	.align 4
main:
	addi sp, sp, -8
	sw sp, s0, 0
	sw sp, ra, 4
	addi s0, sp, 0
	lui a2, 16
	addi a2, a2, 1025
	li a1, 0
	sb a2, a1, 0
_L6:
	lui a0, .Lstring.3
	addi a0, a0, .Lstring.3
	jal ra, r0, @print
	jal r0, r0, @_L6
/* end function main */

