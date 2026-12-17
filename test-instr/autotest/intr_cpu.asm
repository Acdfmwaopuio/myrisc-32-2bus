
.org 0x00000000

// ── 0) 配置中断控制器（0xFFFF_F000，新内存图下偏移 -0x1000）────────────
        li    r9, -0x1000           // r9 = 0xFFFF_F000
        li    r1, 0x280
        sw    r1, 0x28(r9)          // isr_addr[2] = 0x280  (exti[0]=INT0=irq2 -> ISR0)
        li    r1, 0x2B0
        sw    r1, 0x2C(r9)          // isr_addr[3] = 0x2B0  (exti[1]=INT1=irq3 -> ISR1)
        li    r1, 1
        sw    r1, 0x00(r9)          // isr_global_en = 1
        li    r1, 12
        sw    r1, 0x04(r9)          // isr_en = 0b1100（irq2 与 irq3 都使能）
        sw    r0, 0x08(r9)          // isr_trig_type = 0（电平触发）

// ── 1) 预置 9 个编号（放在各自寄存器里，后面每组只用 sw/addi 两条）──
        li    r1, 1
        li    r2, 2
        li    r3, 3
        li    r4, 4
        li    r5, 5
        li    r6, 6
        li    r7, 7
        li    r12, 8
        li    r13, 9

// ── 2) 日志指针 + 请求第一次中断 ────────────────────────────────────
        li    r10, 0x300            // r10 = 日志写入指针
        li    r8, 1
        sw    r8, 0x3F0(r0)         // [握手] tb 见到后拉高 exti[0]

// ── 3) 顺序代码：每组 2 条，把编号追加进日志 ─────────────────────────
        sw    r1, 0x00(r10)         // 编号 1
        addi  r10, r10, 4
        sw    r2, 0x00(r10)         // 编号 2
        addi  r10, r10, 4
        sw    r3, 0x00(r10)         // 编号 3
        addi  r10, r10, 4
        sw    r4, 0x00(r10)         // 编号 4
        addi  r10, r10, 4
        sw    r5, 0x00(r10)         // 编号 5
        addi  r10, r10, 4
        sw    r6, 0x00(r10)         // 编号 6
        addi  r10, r10, 4
        sw    r7, 0x00(r10)         // 编号 7
        addi  r10, r10, 4
        sw    r12, 0x00(r10)        // 编号 8
        addi  r10, r10, 4
        sw    r13, 0x00(r10)        // 编号 9
        addi  r10, r10, 4

// ── 4) 日志结束符 + 请求第二次中断 ──────────────────────────────────
        li    r8, 0x7FF
        sw    r8, 0x00(r10)         // 日志结束符
        addi  r10, r10, 4
        li    r8, 1
        sw    r8, 0x3F4(r0)         // [握手] tb 见到后拉高 exti[1]

// ── 5) 等 ISR1 返回：ISR1 会把 r14 置成 0xBB ────────────────────────
wait2:
        li    r1, 0xBB
        beq   r14, r1, @fin         // 第二次中断进入并成功返回
        beq   r0, r0, @wait2
fin:
        li    r15, 0x0AA            // marker
end:
        beq   r0, r0, @end

.org 0x200
landing:
        li    r13, 0xCC
        sw    r13, 0x3DC(r0)        // 重定向成功的证据（正常返回时这格保持 0）
        beq   r0, r0, @fin          // 汇入原流程（fin: 置 marker）

.org 0x280
isr0:
        li    r8, 0xAA
        sw    r8, 0x3FC(r0)         // 独立证据字：ISR0 已进入（不动 r10）
        li    r11, -0x1000
        lw    r8, 0x3E0(r11)        // ① 软件读回"被中断的 PC"（MMIO 0x3E0）
        sw    r8, 0x3E4(r0)         //    存成独立证据字，tb 拿它和 pc_at_intr 对拍
        li    r8, 8
        sw    r8, 0x04(r11)         // isr_en = 0b1000：关 irq2，留 irq3（挡新脉冲）
        li    r8, 4
        sw    r8, 0x0c(r11)         // 清 irq2 的挂起位（写 1 清除）—— 不写就会重入
        iret

.org 0x2B0
isr1:
        li    r11, -0x1000
        sw    r0, 0x04(r11)         // isr_en = 0：全部关掉（挡新脉冲）
        li    r8, 8
        sw    r8, 0x0c(r11)         // 清 irq3 的挂起位（写 1 清除）
        li    r8, 0xBB
        sw    r8, 0x3F8(r0)         // 独立证据字：ISR1 已进入
        li    r14, 0xBB             // 主程序在 wait2 里等这个值
        // ② 软件改返回地址：下一次 iret 落到 @landing 而不是被中断处
        //   这是抢占式上下文切换缺的那块：读 0x3E0 存 TCB、写 0x3E0 换线程。
        //   （真正切线程时这里写的是 TCB 里存的下一个线程的 PC。）
        li    r8, 0x200             // @landing
        sw    r8, 0x3E0(r11)        // iret_addr = 0x200
        iret
