        .org 0x00

/* 上电入口 */
start:
        li   gp, 1                   // STAT[0] tx_ready(TX FIFO 未满) 掩码
        li   t0, 2                   // STAT[1] rx_req   掩码
        li   s0, 0x0F                // 低 4 位掩码（LED 只碰 ODR[3:0]）

        li   a0, 233                 // 27MHz / 115200 - 1 = 233.4 -> 233
        sw   a0, -0xBFC(zero)        // 0xFFFFF404 UART DIV

        li   a0, 0x0F                // ODR=0xF -> 板载 LED 全灭（低电平点亮）
        sw   a0, -0x800(zero)        // 0xFFFFF800 GPIO ODR

        li   a2, msg_banner
        call prints
        li   a2, msg_help
        call prints
        li   t2, 0                   // 接收/回显计数

/* 主循环：PC 交互（主路径） */
main_loop:
        lw   a0, -0xBF8(zero)        // 轮询 STAT
        and  a0, a0, t0              // rx_req?
        beq  a0, zero, @main_loop

        lbu   a1, -0xC00(zero)        // 读一个字节（一次读=恰好弹出一个）

        // 收到 'L' / 'l' -> 跑一次环回自测（备选路径）
        li   t3, 0x4C                // 'L'
        beq  a1, t3, @do_lb
        li   t3, 0x6C                // 'l'（不想要就删掉这两行）
        beq  a1, t3, @do_lb

        // 其它字节：原样回显（若已确认跳线，则只丢弃，防自激）
        bneq s1, zero, @drain
do_echo:
echo_tx:
        lw   a0, -0xBF8(zero)
        and  a0, a0, gp
        beq  a0, zero, @echo_tx
        sb   a1, -0xC00(zero)

        addi t2, t2, 1               // 收到第几个
        not  t3, t2                  // LED 低电平点亮：写 ~count 就是"显示 count"
        and  t3, t3, s0              // 高 4 位保持 0（那 4 位是 LCD_DEN/I2S）
        sw   t3, -0x800(zero)

        and  t3, t2, s0
        bneq t3, zero, @main_loop    // 每 16 个字节换一行
        li   a2, msg_nl
        call prints
        jal  zero, zero, @main_loop

/* 环回自测（备选）：按 'L' 触发。测完排空 FIFO 回到交互。 */
do_lb:
        call lb_selftest             // 结果：s1 = 失败个数（不打印，避免嵌套）
        beq  s1, zero, @lb_ok
        // 失败：多半是没短接 73-74
        li   a2, msg_fail
        call prints
        li   a0, 0x00                // LED 全亮 = 失败
        sw   a0, -0x800(zero)
        li   s1, 0                   // 没跳线 -> 保持交互回显
        jal  zero, zero, @drain
lb_ok:
        li   a2, msg_pass
        call prints
        li   a0, 0x0F                // LED 全灭 = 通过
        sw   a0, -0x800(zero)
        li   s1, 1                   // 跳线确认 -> 关掉回显（否则自收自激）
        jal  zero, zero, @drain

// 排空 RX FIFO：残留（或环回自收的字节）别带进后面的事务
drain:
        lw   a0, -0xBF8(zero)
        and  a0, a0, t0
        beq  a0, zero, @main_loop
        lbu   a0, -0xC00(zero)        // 丢掉
        jal  zero, zero, @drain

/* 子程序（调用约定见文件头） */

// prints：打印 a2 指向的 NUL 结尾字符串。调用方 `call`，返回 `ret`。破坏 a0/a1/a2。
prints:
print_loop:
        lbu   a1, 0(a2)
        beq  a1, zero, @print_done
print_tx:
        lw   a0, -0xBF8(zero)
        and  a0, a0, gp
        beq  a0, zero, @print_tx
        sb   a1, -0xC00(zero)
        addi a2, a2, 1
        jal  zero, zero, @print_loop
print_done:
        ret

// lb_one：发 a1，等它回读并比较。返回地址在 **s2**（不能用 ra，见文件头）；
//         结果放 t3（0 成功 / 1 失败）。调用方用 `jal zero, zero, @lb_one`。
lb_one:
        // 先把 FIFO 里已有的（可能是上一轮环回/自收的）丢干净，再发本次的
lb_one_drain:
        lw   a0, -0xBF8(zero)
        and  a0, a0, t0
        beq  a0, zero, @lb_one_tx
        lbu   a0, -0xC00(zero)
        jal  zero, zero, @lb_one_drain
lb_one_tx:
        lw   a0, -0xBF8(zero)
        and  a0, a0, gp
        beq  a0, zero, @lb_one_tx
        sb   a1, -0xC00(zero)

        li   t1, 5000                // 等回波超时：5000 次循环 ≈ 25 万拍 ≈ 9ms@27MHz
                                     // （一次循环约 48 拍，远大于一个字节的 2340 拍）
lb_one_wait:
        lw   a0, -0xBF8(zero)
        and  a0, a0, t0
        bneq a0, zero, @lb_one_got
        addi t1, t1, -1
        bneq t1, zero, @lb_one_wait
        li   t3, 1                   // 超时 = 失败
        jalr zero, s2, 0

lb_one_got:
        lbu   a0, -0xC00(zero)
        bneq a0, a1, @lb_one_bad
        li   t3, 0
        jalr zero, s2, 0
lb_one_bad:
        li   t3, 1
        jalr zero, s2, 0

// lb_selftest：跑 5 个环回用例。调用方 `call`，返回 `ret`；返回 s1 = 失败个数。
//              它**不打印**（打印放在主代码里）——这样它内部只调 lb_one，
//              而 lb_one 走 s2 返回、不碰 ra，所以它自己的 ra 一直是好的。
lb_selftest:
        li   s1, 0                   // 失败个数

        li   a1, 0x55
        li   s2, lb_r1
        jal  zero, zero, @lb_one
lb_r1:  add  s1, s1, t3

        li   a1, 0xAA
        li   s2, lb_r2
        jal  zero, zero, @lb_one
lb_r2:  add  s1, s1, t3

        li   a1, 0x00                // 全 0：注意"FIFO 空时读回 0"，所以必须
        li   s2, lb_r3               //          先等到 rx_req 才读（lb_one 就是这么做的）
        jal  zero, zero, @lb_one
lb_r3:  add  s1, s1, t3

        li   a1, 0xFF
        li   s2, lb_r4
        jal  zero, zero, @lb_one
lb_r4:  add  s1, s1, t3

        li   a1, 0x41                // 'A'
        li   s2, lb_r5
        jal  zero, zero, @lb_one
lb_r5:  add  s1, s1, t3

        ret

/* 字符串 */
msg_banner:
        .asciz "\r\n=== myrisc32 USER uart (uart1 @0xFFFFF400) test ===\r\n"
msg_help:
        .asciz "DIV=233 -> 115200 @27MHz. tx=pin73 rx=pin74\r\nType anything -> it is echoed back.\r\nType 'L' -> TX-RX loopback self-test (short pin73-pin74 FIRST;\r\n            if it passes, echo turns off to avoid self-echo).\r\n"
msg_pass:
        .asciz "LOOPBACK RESULT: PASS (tx+rx both ok)\r\n"
msg_fail:
        .asciz "LOOPBACK RESULT: FAIL (no jumper on 73-74? or tx/rx broken)\r\n"
msg_nl:
        .asciz "\r\n"
