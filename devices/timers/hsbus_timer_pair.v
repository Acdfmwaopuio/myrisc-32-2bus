//=============================================================================
// devices/timers/hsbus_timer_pair.v —— **两个 hsbus_timer 通道共用一个握手总线端口**
//
// 命名：`hsbus_` = handshake bus 设备前缀（见 hsbus_timer.v 文件头）。
//
// 为什么不是"两个设备"：本 SoC 里**设备端口是结构性资源**——
// north_bridge_v2.v 的端口列表是写死的 d0_*..d9_*，N_DEV 是 localparam，加一个
// 设备要同时改四处（端口列表 / N_DEV / own_eff / 两处拼接），而且每个端口都带
// 一整套 2:1 MUX 和 own 位。**通道**却几乎是免费的：一个 hsbus_timer 通道 ≈ 70 FF +
// 一个减法器 + 一个比较器。所以"要两个定时器"不该变成"多挂一个设备"，
// 而该变成"一个设备里放两个通道"—— 这就是本文件存在的理由。
//
// ── 地址映射（相对本设备基址，只用 addr[5:2]）────────────────────────────
//   +0x00 CTRL0   +0x04 LOAD0   +0x08 COUNT0   +0x0C STATUS0
//   +0x10 CTRL1   +0x14 LOAD1   +0x18 COUNT1   +0x1C STATUS1
//   +0x20 .. +0x3C 未实现 = **空槽**：读 0、写忽略（不是别名回通道 0）
//
//   ⚠ 本设备只看 **addr[5:2]**，addr[6] 及以上一概不管（由北桥的 MMIO 槽号
//     决定）。于是 base+0x40 会别名回 base+0x00 —— 与 gpio_reg.v 只看 addr[4:2]
//     （每 0x20 字节一轮回）是同一类取舍。真要在设备内部杜绝别名，就得把高位
//     也译进来，那等于把"这个设备占多大"写死在设备里，改内存图时要改两处。
//     现在的约定是：**槽内偏移由本设备负责，槽外由北桥负责**。
//
//   通道选择位 = addr[4]，寄存器序号 = addr[3:2]（由 hsbus_timer.v 用 addr[4:2] 译码）。
//   软件侧因此是整齐的 `base + ch*0x10 + reg`；多通道扩展也只是把 addr[4] 变
//   成 addr[5:4]（4 通道 = 64 字节窗口），本文件的骨架不用动。
//
//   ⚠ 为什么这里要**清掉 addr[4]** 再喂给通道：hsbus_timer.v 是严格译码的
//     （addr[4:2] 八选一，4..7 是空槽），而通道 1 的寄存器在 0x10..0x1C 上，
//     addr[4:2] 会读成 4..7 全部落进空槽。所以本模块把 addr[4] 清零，让两个
//     通道**看到同一套 0x00..0x0C 偏移**，通道选择完全由上面的 valid 门控完成。
//     这不是"翻译地址"，只是把通道选择位从地址里摘掉 —— 通道内部依然严格译码。
//
// ── 两个通道的关系 ───────────────────────────────────────────────────────
//   完全独立：各自的 CTRL/LOAD/COUNT/STATUS、各自的 tick/irq，互不影响（除了
//   共用同一个总线口 —— 一拍只能有一笔事务，这本来就是单主机口的语义）。
//   一个通道做定时器、另一个做计数器（CTRL.SRC=1）是最常见的组合：
//   "1 个定时通道做闸门 + 1 个计数通道数边沿" 就是频率计/转速表。
//
// ── 顺带一句 ─────────────────────────────────────────────────────────────
//   未实现的空槽返回 done=1 / rdata=0（与 north_bridge_v2.v 对未译码地址的处理
//   一致：宁可给一个"错误事务"，也绝不让主机永远等 ready）。
//=============================================================================
module hsbus_timer_pair #
  (
   parameter data_digits = 32
   )
   (
    input wire				clk,
    input wire				rst,

    // ---- 握手总线从机口（与 gpio_reg.v 同名同序）----
    input wire				req_valid,
    input wire				req_we,		// 1 = 写，0 = 读
    input wire [data_digits-1:0]	req_addr,
    input wire [data_digits-1:0]	req_wdata,

    output wire [data_digits-1:0]	req_rdata,
    output wire				req_ready,
    output wire				req_done,

    // ---- 两个通道各自的事件输入（CTRL.SRC=1 时用）----
    input wire				cnt_in0,
    input wire				cnt_in1,

    // ---- 两个通道各自的输出 ----
    output wire				irq0,
    output wire				irq1,
    output wire				tick0,
    output wire				tick1
    );

   //========================================================================
   // 译码：addr[5:2]（4 位 16 槽）
   //   addr[5]=1 → 空槽；addr[4]=通道；addr[3:2]=通道内寄存器
   //========================================================================
   wire hole = req_addr[5];			// 0x20..0x3C：未实现
   wire ch1  = req_addr[4];			// 0x10..0x1C：通道 1
   wire ch0  = ~req_addr[4];

   wire hit  = req_valid && ~hole;

   // 把通道选择位摘掉：两个通道都看到 0x00..0x0C（见文件头注释）
   // ⚠ 两个通道自己的 req_ready/req_done **故意不接**：本层统一生成（所有通道
   //   都是单周期的，接上来也只是把同一根线并联）。verilator 会报
   //   PINCONNECTEMPTY，那是这里的预期行为，不是漏接。
   localparam [data_digits-1:0] CH_SEL_BIT = {{(data_digits-5){1'b0}}, 1'b1, 4'b0};
   wire [data_digits-1:0] ch_addr = req_addr & ~CH_SEL_BIT;

   wire [data_digits-1:0] rd0, rd1;

   hsbus_timer u_ch0(.clk(clk), .rst(rst),
               .req_valid(hit && ch0), .req_we(req_we),
               .req_addr(ch_addr), .req_wdata(req_wdata),
               .req_rdata(rd0), .req_ready(), .req_done(),
               .cnt_in(cnt_in0),
               .irq(irq0), .tick(tick0));

   hsbus_timer u_ch1(.clk(clk), .rst(rst),
               .req_valid(hit && ch1), .req_we(req_we),
               .req_addr(ch_addr), .req_wdata(req_wdata),
               .req_rdata(rd1), .req_ready(), .req_done(),
               .cnt_in(cnt_in1),
               .irq(irq1), .tick(tick1));

   //========================================================================
   // 回读：选中的通道；空槽/未选中给 0（绝不把别通道的数据漏出去）
   //========================================================================
   assign req_rdata = ~hit      ? {data_digits{1'b0}} :
                      ch1       ? rd1 :
                                  rd0;

   assign req_ready = 1'b1;		// 单周期设备：随时可接单
   assign req_done  = req_valid;	// 与事务绑定（空槽也是"一笔完成的错误事务"）

endmodule
