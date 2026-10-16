//=============================================================================
// hsb_sdram.v —— sdram_32b 的握手总线（从机）**数据口**适配器
//
// 位置
// ---------------------------------------------------------------------------
//   CPU/DMA → bus_reg_slice → north_bridge → [本模块] → sdram_32b → 颗粒
//   本模块只做一件事：把"电平式三相信手"翻译成 sdram_32b 要的"单拍 rd/wr
//   脉冲 + 等 busy/data_ready"，并把读数据锁存到 done 电平期间。
//
// 地址语义（重要，接 SoC 前必须看清）
// ---------------------------------------------------------------------------
//   * req_addr 取 **[22:0]** 当字节地址 —— 即"设备不吃基址，直接拿低 23 位"。
//     这是本仓库 RAM 窗口适配器同一套约定（见 soc_v2.v 关于 ram_win_adapter
//     那段注释）：只要求窗口**按自己的大小对齐**。8MB 窗口只要起点 8MB 对齐
//     （例：0x0080_0000）就成立，北桥不必减基址。
//     req_addr[31:23] 被忽略 —— 换句话说，本设备**假定北桥已经做完窗口译码**。
//   * addr[1:0] 被 sdram_32b 忽略（字对齐）。本模块是"**对齐字 + 字节使能**"
//     语义：一次事务 = 一个对齐 32 位字。**不是** ram_win_adapter 那种
//     "以 req_addr 为起点的 4 字节窗口"语义。
//     ⚠ 这个差别会咬人：cpu_2bus_ver.v:118-121 把读回数据按 req_byte_en 做
//       **掩码**、并按"窗口已经对齐到 req_addr"来用；ram_win_adapter 内部做了
//       那个移位。所以要把 SDRAM 直接铺成 CPU 的线性窗口，中间还得有一层
//       窗口/非对齐适配器（见本目录 README「接进 SoC 还差什么」）。
//       本模块服务的是"对齐字"的用法：DMA 大块搬运、或 MMIO 寄存器窗口。
//
// 为什么 rd/wr 必须是**组合**脉冲（本文件最容易写错的地方，也是负例 1）
// ---------------------------------------------------------------------------
//   sdram_32b 的契约：**只有 accepting=1 的那一拍才能发 rd/wr**。刷新到期时
//   accepting 会拉低（控制器优先去发刷新），此时发进去的命令被**静默丢弃**
//   （参考工程实测丢过 335 次写）。
//
//   如果按常规写法把命令"寄存一拍"再发出去：
//     第 N 拍主机抬 valid、从机看到 ready → 第 N+1 拍才把 rd 打出去，
//     而第 N+1 拍 accepting 可能已经因为刷新到期变低 —— 命令丢了，而适配器
//     还在傻等 data_ready/busy，**死等**。
//   所以这里 rd/wr 是 `req_valid && req_ready` 的组合函数：命令**就在 ready
//   成立的那一拍**发出去，而 ready 本身带 accepting，两者天然同拍。
//
//   顺带解决"一条命令发两拍"的问题：一旦进入 st_wait，status 就不是 st_ready，
//   于是 req_ready=0、rd/wr 自动落回 0，命令天然只有一个脉冲。
//
// 为什么 req_ready 要带 accepting（负例 1 的另一半）
// ---------------------------------------------------------------------------
//   req_ready 必须是**组合**的（协议文档「陷阱」一节：ready 打拍会让主机拿到
//   过期 ready，把上一笔的 done 当本笔）。这里 ready = 空闲 && 控制器可接单。
//   于是：
//     * 初始化那 200us 里 ready=0，CPU 访问 SDRAM 会**停住**（总线没有超时
//       通路，这是协议规定的行为，不是 bug）——接 SoC 时要知道这一条。
//     * 刷新的 5 拍窗口里 ready=0，主机等着，命令**不丢**、刷新也**不饿死**。
//
// 完成判据
// ---------------------------------------------------------------------------
//   读：data_ready 那一拍锁存 dout（= sdram_32b 的 dout，组合自 DQ）。
//   写：sdram_32b 没有"写完成"脉冲，按它的契约靠 **busy 起来再落下**判断。
//       所以一次写比读多 1 拍（要看到 busy 落下的那个沿）。
//=============================================================================
`timescale 1ns / 1ps

module hsb_sdram #(
    parameter data_digits = 32,
    parameter ADDR_W      = 23
)(
    input  wire                       clk,
    input  wire                       rst,          // 高有效（与 soc_v2 的 rst 一致）

    // ---- 握手总线从机口（命名/顺序与 devices/gpio_reg.v、hsbus_timer.v 一致）----
    input  wire                       req_valid,
    input  wire                       req_we,       // 1 = 写
    input  wire [data_digits-1:0]     req_addr,     // 字节地址，取 [ADDR_W-1:0]
    input  wire [data_digits-1:0]     req_wdata,
    input  wire [data_digits/8-1:0]   req_byte_en,  // 写用；读忽略
    output wire [data_digits-1:0]     req_rdata,
    output wire                       req_ready,
    output wire                       req_done,
    output wire [1:0]                 status,       // 状态机状态（调试/监控用）

    // ---- sdram_32b 逻辑侧 ----
    input  wire [data_digits-1:0]     sd_dout,
    input  wire                       sd_data_ready,
    input  wire                       sd_busy,
    input  wire                       sd_accepting,
    output wire                       sd_rd,
    output wire                       sd_wr,
    output wire [ADDR_W-1:0]          sd_addr,
    output wire [data_digits-1:0]     sd_din,
    output wire [data_digits/8-1:0]   sd_din_be
);

   localparam st_ready = 2'd0,   // 空闲：可以接单（ready 受控制器 accepting 门控）
              st_wait  = 2'd1,   // 命令已发出，等 data_ready（读）或 busy 落下（写）
              st_done  = 2'd2;   // done 电平：保持到主机撤 req_valid

   reg [1:0]              status_r;
   reg                    wr_r;        // 本笔是写
   reg                    busy_seen;   // 写完成判据：busy 已经起来过
   reg [data_digits-1:0]  rdata_r;

   assign status    = status_r;
   assign req_done  = (status_r == st_done);
   assign req_rdata = rdata_r;
   assign req_ready = (status_r == st_ready) && sd_accepting;

   // ---- 命令派发：组合、单拍、且只在"控制器确实会受理"的那一拍 ----
   assign sd_rd     = req_valid && req_ready && ~req_we;
   assign sd_wr     = req_valid && req_ready &&  req_we;
   assign sd_addr   = req_addr[ADDR_W-1:0];
   assign sd_din    = req_wdata;
   assign sd_din_be = req_byte_en;

   always @(posedge clk)
     if (rst) begin
        status_r  <= st_ready;
        wr_r      <= 1'b0;
        busy_seen <= 1'b0;
        rdata_r   <= {data_digits{1'b0}};
     end else
       case (status_r)
          st_ready:
            if (req_valid && req_ready) begin
               wr_r      <= req_we;
               busy_seen <= 1'b0;
               status_r  <= st_wait;
            end

          st_wait:
            if (wr_r) begin
               // 写：busy 起来再落下 = 控制器把这一笔写完了
               if (sd_busy)         busy_seen <= 1'b1;
               else if (busy_seen)  status_r  <= st_done;
            end else if (sd_data_ready) begin
               // 读：data_ready 那一拍 dout 有效，就着这个沿锁存
               rdata_r  <= sd_dout;
               status_r <= st_done;
            end
          // 读的 data_ready 是**单拍脉冲**，上面这个沿采到的是它拉高的那一拍
          // （组合 dout = data_ready ? DQ : 上次锁存值），与参考 tb 的采样点
          // 同一个位置 —— 不要改到 negedge 采（会与颗粒模型驱动 DQ 同时刻竞争）。

          st_done:
            // 协议：从机必须等主机撤 req_valid 才回空闲，否则下一笔会看到
            // 上一笔的 done 电平
            if (!req_valid) status_r <= st_ready;

          default: status_r <= st_ready;
       endcase

endmodule
