// MyRISC-32 bge/ble 测试程序
// 验证条件 1 (bge): >= 成立(分支) 和 >= 不成立(不分支)
// 验证条件 2 (ble): <= 成立(分支) 和 <= 不成立(不分支)
// 用标签引用的 16 位偏移来跳转
// 结果可见性：addi zero, aX, 0

.org 0
    addi t0, zero, 3           // t0 = 3
    addi t1, zero, 5           // t1 = 5
    addi t2, zero, 3           // t2 = 3
    
    // test1: bge 3 >= 3 → 成立（相等）
    addi a0, zero, 0           // a0 = 0（走不跳路径的标记）
    bge t0, t2, @test1_pass    // 3 >= 3 → 应跳转
    addi a0, zero, 0xFF        // 不跳：a0 = 0xFF（错误）
test1_pass:
    addi a0, zero, 0x10        // 正确：a0 = 0x10
    addi zero, a0, 0           // 标记 test1

    // test2: bge 3 >= 5 → 不成立
    addi a1, zero, 0           // a1 = 0
    bge t0, t1, @test2_fail    // 3 >= 5 → 应不跳转
    addi a1, zero, 0x21        // 正确：a1 = 0x21（紧接指令）
    addi zero, a1, 0           // 标记 test2
test2_fail:
    addi a1, zero, 0xFF        // 跳了才到：a1 = 0xFF（错误）

    // test3: bge 5 >= 3 → 成立（大于）
    addi a2, zero, 0           // a2 = 0
    bge t1, t0, @test3_pass    // 5 >= 3 → 应跳转
    addi a2, zero, 0xFF        // 不跳：a2 = 0xFF（错误）
test3_pass:
    addi a2, zero, 0x30        // 正确：a2 = 0x30
    addi zero, a2, 0           // 标记 test3

    // test4: ble 3 <= 5 → 成立（小于）
    addi a0, zero, 0           // a0 = 0
    ble t0, t1, @test4_pass    // 3 <= 5 → 应跳转
    addi a0, zero, 0xFF        // 不跳：a0 = 0xFF（错误）
test4_pass:
    addi a0, zero, 0x40        // 正确：a0 = 0x40
    addi zero, a0, 0           // 标记 test4

    // test5: ble 3 <= 3 → 成立（相等）
    ble t0, t2, @test5_pass    // 3 <= 3 → 应跳转
    addi a1, zero, 0xFF        // 不跳：a1 = 0xFF（错误）
test5_pass:
    addi a1, zero, 0x50        // 正确：a1 = 0x50
    addi zero, a1, 0           // 标记 test5

    // test6: ble 5 <= 3 → 不成立
    addi a2, zero, 0           // a2 = 0
    ble t1, t0, @test6_fail    // 5 <= 3 → 应不跳转
    addi a2, zero, 0x61        // 正确：a2 = 0x61（紧接指令）
    addi zero, a2, 0           // 标记 test6
test6_fail:
    addi a2, zero, 0xFF        // 跳了才到：a2 = 0xFF（错误）

halt:
    beq zero, zero, @halt       // 无限循环
