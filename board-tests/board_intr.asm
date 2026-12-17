.org 0x00000000

        // ── 配置中断控制器 ─────────────────────────────────────────
        li    r9, -0x1000           // r9 = 0xFFFF_F000
        li    r1, 0x280
        sw    r1, 0x20(r9)          // isr_addr[0] = 0x280
        li    r1, 1
        sw    r1, 0x00(r9)          // isr_global_en = 1
        sw    r1, 0x04(r9)          // isr_en = 0b1
        sw    r0, 0x08(r9)          // isr_trig_type = 0（电平）

        // ── 预置编号 + 日志指针 ────────────────────────────────────
        li    r1, 1
        li    r2, 2
        li    r3, 3
        li    r4, 4
        li    r5, 5
        li    r6, 6
        li    r7, 7
        li    r13, 8
        li    r14, 9
        li    r10, 0x300
        li    r11, 1

.org 0x100
g0:     sw    r11, 0x10(r9)         // 触发 irq0
        sw    r1,  0x00(r10)        // <- 期望 iret_addr = 0x104
        addi  r10, r10, 4
        nop
.org 0x110
g1:     sw    r11, 0x10(r9)
        sw    r2,  0x00(r10)        // 期望 0x114
        addi  r10, r10, 4
        nop
.org 0x120
g2:     sw    r11, 0x10(r9)
        sw    r3,  0x00(r10)        // 期望 0x124
        addi  r10, r10, 4
        nop
.org 0x130
g3:     sw    r11, 0x10(r9)
        sw    r4,  0x00(r10)        // 期望 0x134
        addi  r10, r10, 4
        nop
.org 0x140
g4:     sw    r11, 0x10(r9)
        sw    r5,  0x00(r10)        // 期望 0x144
        addi  r10, r10, 4
        nop
.org 0x150
g5:     sw    r11, 0x10(r9)
        sw    r6,  0x00(r10)        // 期望 0x154
        addi  r10, r10, 4
        nop
.org 0x160
g6:     sw    r11, 0x10(r9)
        sw    r7,  0x00(r10)        // 期望 0x164
        addi  r10, r10, 4
        nop
.org 0x170
g7:     sw    r11, 0x10(r9)
        sw    r13, 0x00(r10)        // 期望 0x174
        addi  r10, r10, 4
        nop
.org 0x180
g8:     sw    r11, 0x10(r9)
        sw    r14, 0x00(r10)        // 期望 0x184
        addi  r10, r10, 4
        nop

/* 收尾：日志结束符 + 完成标记，然后原地打转 */
.org 0x1C0
finish:
        li    r8, 0x7FF
        sw    r8, 0x00(r10)         // 日志结束符
        li    r15, 0x3F00
        li    r8, 0x5A5A
        sw    r8, 0x2C(r15)         // 完成标记 @0x3F2C
end:
        beq   r0, r0, @end

.org 0x280
isr0:
        li    r8, -0x1000           // r8 = intr_ctrl 基址
        lw    r15, 0x03E0(r8)       // r15 = 被中断的 PC（同拍捕获的寄存器）
        li    r8, 0x3F00
        lw    r12, 0x00(r8)         // r12 = 已进入次数
        shli  r12, r12, 2           // count * 4
        add   r12, r12, r8          // &res[count]
        sw    r15, 0x04(r12)        // 记录本次 iret_addr 到 0x3F04+4*count
        lw    r12, 0x00(r8)         // 重新读次数（r12 已被覆盖）
        addi  r12, r12, 1
        sw    r12, 0x00(r8)         // 次数 +1
        li    r8, -0x1000
        li    r12, 1
        sw    r12, 0x000C(r8)       // 清 irq0 挂起位（W1C）
        iret
