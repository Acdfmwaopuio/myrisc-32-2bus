
    .org 0x00

    // 准备测试数据
    addi t0, zero, 1        // t0(r8) = 1
    addi t1, zero, 2        // t1(r9) = 2
    addi t2, zero, 1        // t2(r10)= 1（等于 t0）
    addi s0, zero, -1       // s0(r12)= -1

    addi a0, zero, 0        // a0 = 0
    bneq t0, t1, @test1_target
    addi a1, zero, 0xFF     // 出口A（不该执行如果分支正确）
test1_target:
    addi a0, zero, 0x10     // 出口B（应执行，标志分支跳转成功）

    bneq t0, t2, @test2_target
    addi a1, zero, 0x21     // 出口A（应执行，条件不满足）
test2_target:
    addi a2, zero, 0x20     // 出口B（总是到达，标记此处）

    bgt t1, t0, @test3_target
    addi a0, zero, 0xFF     // 出口A（不该执行）
test3_target:
    addi a1, zero, 0x30     // 出口B

    bgt t0, t1, @test4_target
    addi a0, zero, 0x40     // 出口A（应执行）
test4_target:
    addi a1, zero, 0x41     // 出口B（总是到达）

    bgt s0, t0, @test5_target
    addi a2, zero, 0x50     // 出口A（应执行）
test5_target:
    addi a3, zero, 0x51     // 出口B（总是到达）

    blt t0, t1, @test6_target
    addi a1, zero, 0xFF     // 出口A（不该执行）
test6_target:
    addi a0, zero, 0x60     // 出口B

    blt t1, t0, @test7_target
    addi a1, zero, 0x70     // 出口A（应执行）
test7_target:
    addi a2, zero, 0x71     // 出口B（总是到达）

    blt s0, t0, @test8_target
    addi a1, zero, 0xFF     // 出口A（不该执行）
test8_target:
    addi a0, zero, 0x80     // 出口B

    blt s0, s0, @test9_target
    addi a1, zero, 0x90     // 出口A（应执行）
test9_target:
    addi a2, zero, 0x91     // 出口B（总是到达）

halt:
    beq zero, zero, @halt
