	.text
	.globl dbg_putc
dbg_putc:
	li   t0, 30000
wait:
	csrr t1, zero, 15
	andi t1, t1, 1
	bneq t1, r0, @send
	addi t0, t0, -1
	bneq t0, r0, @wait
	jalr zero, ra, 0		// 超时：丢掉这个字符
send:
	csrrw zero, a0, zero, 15
	jalr zero, ra, 0
