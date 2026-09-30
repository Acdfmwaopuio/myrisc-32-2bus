.text
	.align 4
_start:
	lui sp, 0x4
	lui ra, main
	addi ra, ra, main
	jalr zero, ra, 0

.text
	.align 4
print:
	addi sp, sp, -8
	sw sp, s0, 0
	sw sp, ra, 4
	addi s0, sp, 0
_L1:
	mv a1, a0
	addi a0, a0, 1
	lb a1, a1, 0
	beq a1, r0, @_L3
	li a2, -3072
	sb a2, a1, 0
	jal r0, r0, @_L1
_L3:
	lw ra, sp, 4
	lw s0, sp, 0
	addi sp, sp, 8
	jalr r0, ra, 0
/* end function print */

.text
	.align 4
__sprintf:
	addi sp, sp, -36
	sw sp, a0, 0
	sw sp, a1, 4
	sw sp, a2, 8
	sw sp, a3, 12
	sw sp, s0, 16
	sw sp, ra, 20
	addi s0, sp, 16
	lw t0, sp, 8
	sw sp, t0, 28
	lw t0, sp, 12
	sw sp, t0, 32
	addi a2, sp, 28
	sw sp, a2, -4
_L6:
	mv a2, a1
	addi a1, a1, 1
	lb a3, a2, 0
	beq a3, r0, @_L19
	li t0, 37
	xor a2, a3, t0
	cmpu t0, a2, r0
	sub t0, r0, t0
	addi a2, t0, 1
	bneq a2, r0, @_L9
	mv a2, a0
	addi a0, a0, 1
	sb a2, a3, 0
	jal r0, r0, @_L6
_L9:
	mv a2, a1
	addi a1, a1, 1
	lb a3, a2, 0
	li t0, 37
	xor a2, a3, t0
	cmpu t0, a2, r0
	sub t0, r0, t0
	addi a2, t0, 1
	bneq a2, r0, @_L18
	li a2, 37
	cmpu a2, a3, a2
	shri a2, a2, 31
	bneq a2, r0, @_L17
	li t0, 115
	xor a2, a3, t0
	cmpu t0, a2, r0
	sub t0, r0, t0
	addi a2, t0, 1
	bneq a2, r0, @_L14
	li a2, 115
	cmpu a2, a3, a2
	shri a2, a2, 31
	jal r0, r0, @_L17
_L14:
	lw a3, sp, -4
	lw a2, a3, 0
	addi a3, a3, 4
	sw sp, a3, -4
_L15:
	lb t0, a2, 0
	beq t0, r0, @_L6
	addi a2, a2, 1
	mv a3, a0
	addi a0, a0, 1
	sb a3, t0, 0
	jal r0, r0, @_L15
_L17:
	mv a2, a0
	addi a0, a0, 1
	sb a2, a3, 0
	jal r0, r0, @_L6
_L18:
	mv a2, a0
	addi a0, a0, 1
	li a3, 37
	sb a2, a3, 0
	jal r0, r0, @_L6
_L19:
	li a1, 0
	sb a0, a1, 0
	lw ra, sp, 20
	lw s0, sp, 16
	addi sp, sp, 36
	jalr r0, ra, 0
/* end function __sprintf */

.data
.balign 1
.Lstring.4:
	.byte 37,37,32,102,111,114,109,97
	.byte 116,32,37,115,32,37,115,32
	.byte 37,115,32,37,115,32,37,115
	.byte 0
/* end data */

.data
.balign 1
.Lstring.5:
	.byte 97,114,103,49,0
/* end data */

.data
.balign 1
.Lstring.6:
	.byte 97,114,103,50,0
/* end data */

.data
.balign 1
.Lstring.7:
	.byte 97,114,103,51,0
/* end data */

.data
.balign 1
.Lstring.8:
	.byte 97,114,103,52,0
/* end data */

.data
.balign 1
.Lstring.9:
	.byte 97,114,103,53,0
/* end data */

.text
	.align 4
main:
	addi sp, sp, -8
	sw sp, s0, 0
	sw sp, ra, 4
	addi s0, sp, 0
	subi sp, sp, 12
	mv a0, sp
	addi a2, a0, 8
	lui a1, .Lstring.9
	addi a1, a1, .Lstring.9
	sw a2, a1, 0
	addi a2, a0, 4
	lui a1, .Lstring.8
	addi a1, a1, .Lstring.8
	sw a2, a1, 0
	addi a1, a0, 0
	lui a0, .Lstring.7
	addi a0, a0, .Lstring.7
	sw a1, a0, 0
	lui a3, .Lstring.6
	addi a3, a3, .Lstring.6
	lui a2, .Lstring.5
	addi a2, a2, .Lstring.5
	lui a1, .Lstring.4
	addi a1, a1, .Lstring.4
	li a0, 8192
	jal ra, r0, @__sprintf
	subi sp, sp, -12
	li a0, 8192
	jal ra, r0, @print
_L23:
	jal r0, r0, @_L23
/* end function main */

