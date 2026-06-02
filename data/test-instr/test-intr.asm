.org 0x00
main:
	// 构造基址指针 64K
	lui s0, 0x10

	// 配置 exti[0] 的 ISR 地址：0x1918
	li  t0, 0x1918
	addi t1, s0, 0x20
	sw  t1, t0, 0
	//@0x10
	// 使能全局中断
	li  t0, 1
	sw  s0, t0, 0
	
	// 使能具体中断
	li  t0, 1
	addi t1, s0, 0x4
	//@0x20
	sw  t1, t0, 0

loop:
	nop
	beq zero, zero, @loop

.org 0x1918 // 对齐 4 字节
exti0_isr:
	// 关闭具体中断
	li  t0, 0
	addi t1, s0, 0x4
	sw  t0, t1, 0	
	iret
