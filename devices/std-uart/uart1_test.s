//=============================================================================
// uart1_test.s -- 【用户串口 uart1】板上功能测试（**不是调试口**）
//
// 位置
// ----------------------------------------------------------------------------
//   原在 devices/uart/，2026-10-02 随那个目录一起归档（devices/uart/ 里那套
//   自己写的 uart_tx/uart_rx 已移进 legacy/uart/），本程序搬到 devices/std-uart/
//   —— 它测的一直是 std-uart 那份 uart_dev，跟 devices/uart/ 没有关系。
//
// 被测对象
// ----------------------------------------------------------------------------
//   SoC 里的**应用串口** uart_dev（devices/std-uart/uart_dev.v）：
//     * 北桥设备 6，MMIO 基址 0xFFFF_F400 —— 从 r0 偏移 -0xC00
//         +0x00 DATA  [-0xC00] 写=入 TX FIFO(要求 tx_ready) / 读=从 RX FIFO 取一个
//         +0x04 DIV   [-0xBFC] 位周期 = DIV+1 个 clk
//         +0x08 STAT  [-0xBF8] [0]tx_ready(TX FIFO 未满) [1]rx_req [2]tx_busy
//                              [3]rx_full [4]rx_empty
//     * 引脚：uart1_tx = pin 73，uart1_rx = pin 74（见 tops/dbg/dbg.cst）
//   ⚠ 跟调试口 dbg_rx/dbg_tx（pin 70/69、DM 自带、dbg_reload=233）**无关**。
//     下载程序走的是调试口，测试输出走的是 pin 73。
//
// 接线（PC 侧用 USB 转 TTL 串口）
// ----------------------------------------------------------------------------
//     USB转TTL TX  ->  板子 pin 74  (uart1_rx)
//     USB转TTL RX  <-  板子 pin 73  (uart1_tx)
//     USB转TTL GND --  板子 GND
//     上位机：115200 8N1，无流控
//
// 波特率
// ----------------------------------------------------------------------------
//     位周期 = DIV+1 个 clk。板上 27MHz 晶振**直连** -> DIV=233 得 115200(+0.16%)
//     ⚠ DIV 复位值是 116（那是给 13.5MHz 用的），本程序开头就改写它。
//
// 怎么用（**PC 交互是主路径**）
// ----------------------------------------------------------------------------
//   上电后先打两行说明，然后进入交互：
//     * 你在串口终端里打**任何字符** -> 原样回显（同时证明 RX 与 TX）；
//       LED 低 4 位跟着接收计数走，每 16 个字节自动换一行。
//     * 打 **'L'（或 'l'）** -> 跑一次"TX-RX 环回自测"（备选路径）：
//       把 0x55/0xAA/0x00/0xFF/'A' 依次发出去再收回来核对，打 PASS/FAIL。
//       ⚠ 它要求先把板上 **pin73 与 pin74 短接**；没短接就会打 FAIL
//         （"no jumper?"），这本身也是有用信息。
//       测完自动排空 RX FIFO 回到交互，不会卡死。
//     ⚠ 触发字符**小写 'l' 也认**，所以打 `hello` 这种词会被那个 'l' 截断：
//       前面的字符正常回显，到 'l' 就去跑自测、剩下的被排空丢掉。嫌烦就把
//       下面那两行 `li t3, 0x6C` 删掉，只留大写 'L'。
//   * 上电**不会**再偷偷发探测字节去摸跳线（那会往你终端里塞一个 'U'）。
//
// 怎么跑
// ----------------------------------------------------------------------------
//   板上比特流必须带 `-D USE_USART`（否则设备 6 被整块裁掉，写寄存器没反应）。
//   程序经**调试口**下载（DM 走 dbg_rx/dbg_tx）：
//     python3 tops/dbg/dbg_host.py --port /dev/ttyUSB2 \
//         --prog devices/std-uart/uart1_test.s --secs 30
//   ⚠ **认端口别认 ttyUSB 编号**，它会漂。用这个看身份：ls -l /dev/serial/by-id/
//     本机实测（2026-10-02）：
//       usb-1a86_USB_Serial-if00-port0        -> ttyUSB0  CH340 外部 USB-TTL = **用户口**
//       usb-SIPEED_USB_Debugger_*-if00-port0  -> ttyUSB1  板载调试器 **JTAG**（不是串口！）
//       usb-SIPEED_USB_Debugger_*-if01-port0  -> ttyUSB2  板载调试器 UART = **调试口**
//     踩过的坑：在 ttyUSB1 上开 miniterm 只会收到 JTAG 的无效字节，看着像"全是乱码"，
//     其实是认错了口 —— 跟本程序、波特率都没关系。
//
// 常见现象对照
// ----------------------------------------------------------------------------
//   * 完全没输出             -> 比特流没带 USE_USART / 引脚 73 接错 / 没共地
//   * 有输出但全是乱码       -> 波特率：确认时钟 27MHz、DIV=233、上位机 115200；
//                               或者根本没接在 pin73/74 上（见上面"认端口"）
//   * 说明打出来了，打字没反应 -> RX 方向：pin 74 接错 / 上位机 TX 没接 / 未共地
//   * 打字有回显             -> 收发都通（主路径通过）
//   * 短接 73-74 后打 'L' 得 PASS -> 闭环全通，不依赖 PC
//
// 调用约定（本程序用 `call` / `ret` 伪指令）
// ----------------------------------------------------------------------------
//   `call target` 展开成 `jal ra, zero, @target`（**PC 相对**），`ret` = `jalr zero, ra, 0`。
//   ⚠ 2026-10-02 之前 `call` 展开成 `jalr ra, zero, @target`：@label 回填的是
//     PC 相对偏移（S−P），而 jalr 的基址是**寄存器** —— PC 变成 "target − 本条地址"，
//     调用点不在地址 0 就必然跳错（详见 tools/assembler/src/preprocessor.c 里
//     `call` 那条注释；回归是仓库根的 `make jal-tb`）。本程序是该 bug 修好之后
//     第一个真实使用 `call` 的程序。
//   寄存器分工：
//     * `prints` / `lb_selftest` 是"自己用 ra"的普通子程序：调用方 `call`，返回 `ret`；
//     * `lb_one` 是 `lb_selftest` **内部**调的叶子：它不能用 ra（会把 lb_selftest
//       的返回地址踩掉，而本程序不建栈），所以返回地址走 s2，调用方用
//       `jal zero, zero, @lb_one`（rd=zero，不碰 ra）。
//   s1 兼两个用途：跑自测时是失败个数；自测通过后置 1 = "回显已关闭（有跳线，
//   再回显就会自己收自己无限刷屏）"。
//=============================================================================
        .org 0x00

//-----------------------------------------------------------------------------
// 上电入口
//-----------------------------------------------------------------------------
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

//-----------------------------------------------------------------------------
// 主循环：PC 交互（主路径）
//-----------------------------------------------------------------------------
main_loop:
        lw   a0, -0xBF8(zero)        // 轮询 STAT
        and  a0, a0, t0              // rx_req?
        beq  a0, zero, @main_loop

        lbu   a1, -0xC00(zero)        // 读一个字节（一次读=恰好弹出一个）

        // ---- 收到 'L' / 'l' -> 跑一次环回自测（备选路径）----
        li   t3, 0x4C                // 'L'
        beq  a1, t3, @do_lb
        li   t3, 0x6C                // 'l'（不想要就删掉这两行）
        beq  a1, t3, @do_lb

        // ---- 其它字节：原样回显（若已确认跳线，则只丢弃，防自激）----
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

//-----------------------------------------------------------------------------
// 环回自测（备选）：按 'L' 触发。测完排空 FIFO 回到交互。
//-----------------------------------------------------------------------------
do_lb:
        call lb_selftest             // 结果：s1 = 失败个数（不打印，避免嵌套）
        beq  s1, zero, @lb_ok
        // ---- 失败：多半是没短接 73-74 ----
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

//-----------------------------------------------------------------------------
// 子程序（调用约定见文件头）
//-----------------------------------------------------------------------------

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

//-----------------------------------------------------------------------------
// 字符串
//-----------------------------------------------------------------------------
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
