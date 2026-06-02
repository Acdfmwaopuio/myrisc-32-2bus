.org 0x00
main:
	// 构造基址指针 64K
	addi r1, r0, 0x0001
	shli r1, r1, 16

	// 配置exti[0]的 ISR地址:0x1918
	addi r2, r0, 0x1918 //r2存储isr地址
	addi r3, r1, 0x20 //r3存储配置寄存器地址

	sw r3, r2, 0

	//使能全局中断
	addi r3, r1, 0
	addi r2, r0, 1
	sw r3, r2, 0
	
	//使能具体中断
	addi r3, r1, 0x4
	addi r2, r0, 0x1
	sw r3, r2, 0

loop:
	addi r0, r0, 0
	beq r0, r0, @loop

.org 0x1918 //对齐4byte
exti0_isr:
	//关闭具体中断
	addi r3, r1, 0x4
	addi r2, r0, 0x0
	sw r3, r2, 0	
	iret
