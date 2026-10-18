//=============================================================================
// sdram.asm -- SDRAM 设备（经北桥的设备 11/12）CPU 级端到端测试
//
// 为什么要这条：设备本身已在 devices/sdram/ 里单独测过（正例 + 6 负例），
//   但"接进 SoC"要验的是**另外三件事**：
//     1) 北桥译码：0x0080_0000 必须落到设备 11（8 处拼接里漏一处就会错位）
//     2) 窗口语义端到端：CPU 的非对齐 lw/sw/lbu/sb 由设备侧保证（cpu_2bus_ver.v
//        只按 req_byte_en 掩码、不做移位，移位必须在设备里做）
//     3) 配置口（设备 12，0xFFFF_E800）能读，且 RAM/MMIO 没被踩
//
// 本程序**不自己算期望值** —— 它只负责"写已知值、把读到的原样存进 RAM"，
//   期望值由 sdram_tb.v 从**颗粒模型内部阵列**（独立裁判）算出来比对。
//   自己算期望值等于拿被测对象当裁判（device 那套测试里踩过这个坑）。
//
// 只用 addi/lw/lbu/sw/sb/lui/nop（不碰分支/jal，与其它 autotest 一致）。
// 结束标志：r15 = 0xAA（marker），tb 见到再采样。
//
// 结果存放（tb 按这张表读 RAM）：
//   0x100..0x10C  对齐读回的 4 个字
//   0x110/0x114   非对齐 lw（off=1 / off=2）读回的原值
//   0x118         非对齐 lbu（off=1）读回的原值
//   0x11C         非对齐 sb 后 lbu 读回的原值
//   0x120         非对齐 sb 所在那个字的整字读回
//   0x124         SDRAM 配置口 +0x00 = REF_PERIOD
//   0x128         SDRAM 配置口 +0x08 = STATUS
//   0x12C         RAM（0x200）往返值
//   0x130         GPIO ODR（0xFFFF_F800）往返值
//=============================================================================

.org 0x00000000
start:
    lui   r10, 0x0800            // r10 = SDRAM 窗口基址 0x0080_0000（lui 左移 12 位！）
    lui   r11, 0xFFFFE           // r11 = 0xFFFF_E000（SDRAM 配置口所在 1K 槽）
    lui   r12, 0xFFFFF           // r12 = 0xFFFF_F000（GPIO 槽）

    // ---- [1] 窗口前 0x20 字节铺满已知图案（8 个对齐字，保证每个字节都有定义，
    //          后面非对齐读的期望值才不会含 x）----
    addi  r1, r0, 0x0111
    sw    r1, 0x000(r10)
    addi  r1, r0, 0x0222
    sw    r1, 0x004(r10)
    addi  r1, r0, 0x0333
    sw    r1, 0x008(r10)
    addi  r1, r0, 0x0444
    sw    r1, 0x00C(r10)
    addi  r1, r0, 0x0555
    sw    r1, 0x010(r10)
    addi  r1, r0, 0x0666
    sw    r1, 0x014(r10)
    addi  r1, r0, 0x0777
    sw    r1, 0x018(r10)
    addi  r1, r0, 0x0888
    sw    r1, 0x01C(r10)

    // ---- [2] 对齐读回前 4 个字（tb 比对 + 与颗粒阵列对拍）----
    lw    r1, 0x000(r10)
    sw    r1, 0x100(r0)
    lw    r1, 0x004(r10)
    sw    r1, 0x104(r0)
    lw    r1, 0x008(r10)
    sw    r1, 0x108(r0)
    lw    r1, 0x00C(r10)
    sw    r1, 0x10C(r0)

    // ---- [3] 非对齐写（sw 到 off=1/2/3）——窗口层必须把它拆成两个字 ----
    addi  r2, r0, 0x0A1B
    sw    r2, 0x011(r10)          // off=1：覆盖字节 0x11..0x14（跨两个字）
    addi  r2, r0, 0x0C2D
    sw    r2, 0x016(r10)          // off=2：覆盖 0x16..0x19
    addi  r2, r0, 0x0E3F
    sw    r2, 0x01B(r10)          // off=3：覆盖 0x1B..0x1E

    // ---- [4] 非对齐读：lw（off=1 / off=2）与 lbu（off=1）----
    //     期望值由 tb 用"颗粒阵列里 A/B 两个字按窗口定义拼"算出来
    lw    r3, 0x011(r10)
    sw    r3, 0x110(r0)
    lw    r3, 0x016(r10)
    sw    r3, 0x114(r0)
    lbu    r3, 0x011(r10)          // byte_en=0x1（微码常量）+ 地址带 off
    sw    r3, 0x118(r0)

    // ---- [5] 非对齐单字节写（sb at off=1）+ 读回 ----
    addi  r4, r0, 0x0005
    sb    r4, 0x009(r10)          // 只写字节 0x09（= 字 0x08 的第 1 字节）
    lbu    r4, 0x009(r10)
    sw    r4, 0x11C(r0)
    lw    r4, 0x008(r10)          // 整字读回：只有那一个字节该变
    sw    r4, 0x120(r0)

    // ---- [6] SDRAM 配置口（设备 12）：REF_PERIOD 与 STATUS ----
    lw    r5, 0x800(r11)          // +0x00 REF_PERIOD（复位默认 384 拍）
    sw    r5, 0x124(r0)
    lw    r5, 0x808(r11)          // +0x08 STATUS
    sw    r5, 0x128(r0)

    // ---- [7] 邻居没被踩：block0 RAM 与 GPIO MMIO 仍然正常 ----
    addi  r6, r0, 0x0077
    sw    r6, 0x200(r0)
    lw    r6, 0x200(r0)
    sw    r6, 0x12C(r0)
    addi  r6, r0, 0x005A
    sw    r6, 0x800(r12)          // GPIO0 ODR 是 4 位，0x5A 低 4 位 = 0xA
    lw    r6, 0x800(r12)
    sw    r6, 0x130(r0)

    addi  r15, r0, 0xAA           // marker
    nop
    nop
    nop
    nop
    // 之后自然跑进全 0 区（等价 nop）；tb 收到 marker 就收工
