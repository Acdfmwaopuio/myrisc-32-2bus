// Disassembly of data/ram_init.hex

    // @00000000
    lui sp, 0x00004
    // @00000004
    addi sp, sp, 0
    // @00000008
    jal ra, zero, 80	// -> @0058
    // @0000000C
    addi sp, sp, -8
    // @00000010
    sw sp, s0, 0
    // @00000014
    sw sp, ra, 4
    // @00000018
    addi s0, sp, 0
    // @0000001C
    lb a2, a0, 0
    // @00000020
    beq a2, zero, 24
    // @00000024
    addi a0, a0, 1
    // @00000028
    lui a3, 0x00010
    // @0000002C
    addi a3, a3, 1024
    // @00000030
    sb a3, a2, 0
    // @00000034
    jal zero, zero, -24	// -> @001C
    // @00000038
    lw ra, sp, 4
    // @0000003C
    lw s0, sp, 0
    // @00000040
    addi sp, sp, 8
    // @00000044
    jalr zero, ra, 0	// -> @0044
    .word 0x6C6C6568       // unknown opcode 0x68
    .word 0x6F77206F       // unknown opcode 0x6F
    .word 0x0A646C72       // unknown opcode 0x72
    // @00000054
    .word 0x00000000  // opcode 0 (or just data 0x0)
    // @00000058
    addi sp, sp, -8
    // @0000005C
    sw sp, s0, 0
    // @00000060
    sw sp, ra, 4
    // @00000064
    addi s0, sp, 0
    // @00000068
    lui a2, 0x00010
    // @0000006C
    addi a2, a2, 1025
    // @00000070
    addi a1, zero, 0
    // @00000074
    sb a2, a1, 0
    // @00000078
    lui a0, 0x00000
    // @0000007C
    addi a0, a0, 72
    // @00000080
    jal ra, zero, -116	// -> @000C
    // @00000084
    jal zero, zero, -12	// -> @0078

// 34 条指令
