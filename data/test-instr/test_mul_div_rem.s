// MyRISC-32 乘除指令最小测试
// 汇编: myrisc32-none-abi-as -i test_mul_div_rem.s -o test_mul_div_rem.hex -f hex

.org 0x0000
	// === I-type: muliu ===
	//0x0
    addi r5, r0, 10        // r5 = 10
    muliu r6, r5, 20       // r6 = 10 * 20 = 200

    // === I-type: diviu ===
    addi r5, r0, 100       // r5 = 100
    diviu r7, r5, 7        // r7 = 100 / 7 = 14
//0x10
    // === I-type: remiu ===
    addi r5, r0, 100       // r5 = 100
    remiu r8, r5, 7        // r8 = 100 % 7 = 2

    // === R-type: mulu ===
    addi r5, r0, 15        // r5 = 15
    addi r6, r0, 12        // r6 = 12
//0x20
	mulu r9, r5, r6        // r9 = 15 * 12 = 180

    // === R-type: divu ===
    addi r5, r0, 255       // r5 = 255
    addi r6, r0, 16        // r6 = 16
    divu r10, r5, r6       // r10 = 255 / 16 = 15

	// === R-type: remu ===
	//0x30
    addi r5, r0, 255       // r5 = 255
    addi r6, r0, 16        // r6 = 16
    remu r11, r5, r6       // r11 = 255 % 16 = 15

    // 死循环
    beq r0, r0, 0
