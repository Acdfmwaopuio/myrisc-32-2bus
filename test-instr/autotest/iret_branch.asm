
.org 0x00000000

// ── 配置中断控制器：exti[0] = INT0 = irq2 -> ISR @0x300 ────────────
//    ⚠ 2026-11 起 exti[0] 不再与定时器线或（irq_map.v 一位一个源）：
//       exti[0]=INT0=2、exti[1]=INT1=3，irq0 现在是 T0。
        li    r9, -0x1000           // r9 = 0xFFFF_F000
        li    r1, 0x300
        sw    r1, 0x28(r9)          // isr_addr[2] = 0x300（INT0 -> ISR）
        li    r1, 1
        sw    r1, 0x00(r9)          // isr_global_en = 1
        li    r1, 4
        sw    r1, 0x04(r9)          // isr_en = bit2（只开 irq2）
        sw    r0, 0x08(r9)          // isr_trig_type = 0（电平触发）

        li    r8, 0x0BAD            // fall-through 证据值（正数，避开 li 的符号扩展）

// ── 跳到自循环。用显式跳转跨过中间空白，不依赖"未定义编码回落到取指"的行为 ──
        jal   r0, r0, @self

// ── 被测点 @0x200：无限自循环 ───────────────────────────────────────
//    每个指令边界(mpc==0)的前一条微指令都是 0x200 这条 beq。
.org 0x00000200
self:
        beq   r0, r0, @self         // 0x200  恒真，跳到自身
        sw    r8, 0x3F8(r0)         // 0x204  fall-through：返回地址错时才会执行
        beq   r0, r0, @trap         // 0x208
trap:
        beq   r0, r0, @trap         // 0x20C  停在 fall-through 一侧

// ── ISR @0x300：关中断 + 清挂起 + iret，不碰 r8 ─────────────────────
.org 0x00000300
isr0:
        li    r11, -0x1000
        sw    r0, 0x04(r11)         // isr_en = 0（挡新脉冲）
        li    r12, 4
        sw    r12, 0x0c(r11)        // 清 irq2 挂起位
        iret
