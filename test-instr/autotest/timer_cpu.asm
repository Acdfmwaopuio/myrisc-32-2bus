
.org 0x00000000

// ── 0) 配置中断控制器（0xFFFF_F000；只开 irq0 / irq1 两位）──────────────
        li    r9, -0x1000           // r9 = 0xFFFF_F000
        li    r1, 0x280
        sw    r1, 0x20(r9)          // isr_addr[0] = 0x280  (irq0 -> ISR0)
        li    r1, 0x2B0
        sw    r1, 0x24(r9)          // isr_addr[1] = 0x2B0  (irq1 -> ISR1)
        li    r1, 1
        sw    r1, 0x00(r9)          // isr_global_en = 1
        li    r1, 3
        sw    r1, 0x04(r9)          // isr_en = 0b11
        sw    r0, 0x08(r9)          // 电平触发

        li    r9, -0x1400           // r9 = 0xFFFF_EC00
        sw    r0, 0x08(r9)          // COUNT0 = 0
        li    r1, 20
        sw    r1, 0x04(r9)          // LOAD0 = 20  -> 使能后约 20 拍到期
        sw    r0, 0x18(r9)          // COUNT1 = 0
        li    r1, 120
        sw    r1, 0x14(r9)          // LOAD1 = 120 -> 明显晚于通道 0
        li    r1, 5
        sw    r1, 0x00(r9)          // CTRL0 = 0b00101：启动通道 0
        sw    r1, 0x10(r9)          // CTRL1 = 0b00101：启动通道 1

// ── 2) 等两个 ISR ───────────────────────────────────────────────────────
wait0:
        li    r1, 0xCC
        beq   r14, r1, @wait1       // 通道 0 的中断进去了
        beq   r0, r0, @wait0
wait1:
        li    r1, 0xBB
        beq   r13, r1, @cnt_phase   // 通道 1 的中断也进去了
        beq   r0, r0, @wait1

cnt_phase:
        li    r9, -0x800            // r9 = 0xFFFF_F800（GPIO：+0x00 ODR / +0x04 IDR）
        li    r1, 1
        sw    r1, 0x00(r9)          // ODR[0] = 1：**释放** gpio[0]
        li    r9, -0x1400           // r9 = 0xFFFF_EC00（定时器）
        li    r1, -1
        sw    r1, 0x08(r9)          // COUNT0 = 0xFFFFFFFF：累计计数的起点
        li    r1, 0x19              // CTRL0 = 0b11001 = EN|SRC|EDGE
                                    //   单次 / 无中断 / 计数源=外部 / 数下跳沿
        sw    r1, 0x00(r9)          // 使能通道 0（计数器模式）
        li    r1, 0xE1
        sw    r1, 0x3F0(r0)         // [握手] tb 见到这个字就开始发脉冲
wait3:
        li    r1, 0xE2
        lw    r2, 0x3F4(r0)
        beq   r2, r1, @read_cnt     // tb 把脉冲发完了
        beq   r0, r0, @wait3
read_cnt:
        lw    r3, 0x08(r9)          // 读回计数结果
        sw    r3, 0x308(r0)         // 存成证据字，tb 拿去比对

// ── 4) 结束 ─────────────────────────────────────────────────────────────
fin:
        li    r15, 0x5A             // marker：上面全部走完
end:
        beq   r0, r0, @end

.org 0x280
isr0:
        li    r12, -0x1400
        li    r8, 1
        sw    r8, 0x0C(r12)         // 1) ch0 STATUS：写 1 清（撤掉 irq0 电平）
        li    r11, -0x1000
        li    r8, 1
        sw    r8, 0x0C(r11)         // 2) intr_ctrl 挂起位 bit0：写 1 清除
        li    r8, 0xAA
        sw    r8, 0x300(r0)         // 证据字：ISR0 进来过
        li    r14, 0xCC             // 主程序在 wait0 里等这个值
        iret

/* ISR1 @0x2B0（irq1 = 定时器通道 1）—— 同样两步 ack */
.org 0x2B0
isr1:
        li    r12, -0x1400
        li    r8, 1
        sw    r8, 0x1C(r12)         // 1) ch1 STATUS：写 1 清
        li    r11, -0x1000
        li    r8, 2
        sw    r8, 0x0C(r11)         // 2) intr_ctrl 挂起位 bit1：写 1 清除
        li    r8, 0xBB
        sw    r8, 0x304(r0)         // 证据字：ISR1 进来过
        li    r13, 0xBB             // 主程序在 wait1 里等这个值
        iret
