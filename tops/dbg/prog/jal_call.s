
	.org 0x00
start:
	addi r11, r0, 0x1000      // r11 = 0x0000_1000（观察窗口，在程序区之外）
	call func                 // 调用；r1 应该是 0x00000008（本条指令地址 + 4）

after:
	addi r2, r0, 0x11         // "回来了"
	sw   r2, 4(r11)           // mem[0x1004] = 0x11

here:
	jal  zero, r0, @here      // 停在这：死循环，不再往下走（不写任何内存）

func:
	addi r3, r0, 0x22         // "函数执行了"
	sw   r3, 8(r11)           // mem[0x1008] = 0x22
	sw   r1, 0(r11)           // mem[0x1000] = r1（call 存下来的返回地址）
	ret                       // = jalr zero, r1, 0，用 call 存下的返回地址返回
