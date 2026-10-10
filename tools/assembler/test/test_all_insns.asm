// 测试所有已注册指令
.org 0x0000

start:
    // ========== 零操作数指令 (FMT_NONE) ==========
    nop
    iret

    // ========== CSR 家族（FMT_CSR；CSR 号 = R[rs2] + sext12(offset)）==========
    csrr  r3, r0, 0
    csrr  r4, r5, -4
    csrrw r0, r1, r0, 0
    csrrw r2, r2, r0, 0
    
    // ========== ALU I-type 立即数指令 (FMT_I) ==========
    addi r1, r0, 10
    shli r2, r1, 4
    shri r3, r2, 2

    // ========== PC 相对取址（I-type，编码与 lui 逐位同形）==========
    auipc r5, 0x12345
    
    // ========== ALU R-type 算术逻辑指令 (FMT_R) ==========
    add r4, r1, r2
    cmp r5, r3, r4
    and r6, r4, r5
    or  r7, r5, r6
    shl r8, r6, r7
    shr r9, r7, r8
    
    // ========== 伪指令 not（展开为 nor r10, r9, r0） ==========
    not r10, r9
    
    // ========== 跳转指令 (FMT_I) ==========
    jalr r0, r0, @end
    
    // ========== 条件分支指令 (FMT_SW) ==========
    beq r0, r0, @end
    bneq r0, r1, @end
    bgt r1, r0, @end
    blt r0, r1, @end
    
    // ========== 加载指令 (FMT_I) ==========
    lw r11, 100(r0)
    
    // ========== 存储指令 (FMT_SW) ==========
    sw r11, 200(r0)
    
end:
    nop
