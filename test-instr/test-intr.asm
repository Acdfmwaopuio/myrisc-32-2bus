// 【手动轨迹】配合 tbs/cputb-exti.v（`make test_intr`）手动看逐拍轨迹用，不是自动回归。
.org 0x00
main:
	// intr_ctrl 基址 0xFFFF_F000（新内存图：MMIO 在顶端 32K，偏移 -0x1000）
	li  s0, -0x1000

	// 配置 exti[0] 的 ISR 地址：0x1918
	li  t0, 0x1918
	addi t1, s0, 0x20
	sw  t0, 0(t1)
	//@0x10
	// 使能全局中断
	li  t0, 1
	sw  t0, 0(s0)
	
	// 使能具体中断
	li  t0, 1
	addi t1, s0, 0x4
	//@0x20
	sw  t0, 0(t1)

loop:
	beq zero, zero, @loop

.org 0x1918 // 对齐 4 字节
exti0_isr:
	// 关闭具体中断
	li  t0, 0
	addi t1, s0, 0x4
	sw  t0, 0(t1)	
	iret
