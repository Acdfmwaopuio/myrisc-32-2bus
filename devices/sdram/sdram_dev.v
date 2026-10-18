//=============================================================================
// sdram_dev.v —— SDRAM 作为**一个独立总线设备**的封装
//
//   CPU/DMA → bus_reg_slice → north_bridge ──┬─→ hsb_sdram_win（窗口层）
//                                            │        ↓
//                                            │   hsb_sdram（字级）
//                                            └─→ hsb_sdram_cfg  （配置口）
//                                                     ↓
//                                                sdram_32b → 颗粒
//
// 端口语义
// ---------------------------------------------------------------------------
//   数据口 d_*：**字节窗口语义**（与 ram_win_adapter 逐字一致）
//       读：返回从 req_addr 起的 4 个字节，小端装进 req_rdata[7:0..31:24]
//       写：req_byte_en[k]=1 时把 req_wdata[8k+7:8k] 写到字节地址 req_addr+k
//       req_addr[1:0] 只是字节指针 —— **非对齐访问可用，由设备保证**
//       ⚠ 为什么必须这样：cpu_2bus_ver.v:118-121 只按 req_byte_en 做掩码、
//         **不做移位**，移位是设备侧的活（ram_win_adapter.v 头 6~12 行写明）。
//       地址取 [22:0]，窗口须按 8MB 对齐；字 idx+1 在窗口顶端**自然回卷**。
//   配置口 c_*：4 个寄存器，偏移 req_addr[4:2]，0x10..0x1C 严格读 0/写忽略
//   两个口**完全独立**：配置口不依赖控制器初始化完成（上电后立刻能写
//   REF_PERIOD），数据口在初始化完成前 ready=0。
//
// 时钟
// ---------------------------------------------------------------------------
//   clk_sdram 必须是 clk 的 **180° 相移**（参考工程用 PLL 的 clkoutp），
//   直接驱动 SDRAM_CLK 脚。本仓库顶层目前没有 PLL —— 接 SoC 时这是必须先
//   解决的一件事（参考工程 gowin_rpll/gowin_rpll.v 就是为这个存在的）。
//   仿真里 clk_sdram = ~clk 即可。
//
// 复位
// ---------------------------------------------------------------------------
//   本仓库约定 rst 高有效（soc_v2 的 rst 就是高有效、上电约 256 拍）。
//   sdram_32b 用低有效 resetn，这里取反给它。
//   ⚠ sdram_32b 内部还有自己的 **200us 上电等待**（27MHz → 5400 拍），
//     与 soc 那条 256 拍复位链是**串行**的：从上电到 SDRAM 可用约 200us。
//     这期间数据口 ready=0，CPU 若访问 SDRAM 会停住 5400 拍。
//
// 资源（待实测）
// ---------------------------------------------------------------------------
//   sdram_32b 参考工程实测约 1000~1200 LUT 类单元 + 630 FF + 0 BSRAM；
//   本封装的两个适配器另加约 60~100 LUT / 60 FF。资源富余（HEAD 是
//   LUT4 64% / BSRAM 63%），BSRAM 不占是关键。
//=============================================================================
`timescale 1ns / 1ps

module sdram_dev #(
    parameter data_digits = 32,
    parameter FREQ        = 27_000_000,
    parameter ADDR_W      = 23
)(
    input  wire                       clk,
    input  wire                       clk_sdram,   // clk 的 180° 相移
    input  wire                       rst,         // 高有效

    // ---- 数据口（握手总线从机）----
    input  wire                       d_valid,
    input  wire                       d_we,
    input  wire [data_digits-1:0]     d_addr,
    input  wire [data_digits-1:0]     d_wdata,
    input  wire [data_digits/8-1:0]   d_byte_en,
    output wire [data_digits-1:0]     d_rdata,
    output wire                       d_ready,
    output wire                       d_done,
    output wire [1:0]                 d_status,

    // ---- 配置口（握手总线从机）----
    input  wire                       c_valid,
    input  wire                       c_we,
    input  wire [data_digits-1:0]     c_addr,
    input  wire [data_digits-1:0]     c_wdata,
    output wire [data_digits-1:0]     c_rdata,
    output wire                       c_ready,
    output wire                       c_done,
    output wire [1:0]                 c_status,

    // ---- 颗粒引脚 ----
    inout  wire [data_digits-1:0]     SDRAM_DQ,
    output wire [10:0]                SDRAM_A,
    output wire [1:0]                 SDRAM_BA,
    output wire                       SDRAM_nCS,
    output wire                       SDRAM_nWE,
    output wire                       SDRAM_nRAS,
    output wire                       SDRAM_nCAS,
    output wire                       SDRAM_CLK,
    output wire                       SDRAM_CKE,
    output wire [3:0]                 SDRAM_DQM,

    // ---- 调试/监控（可选接 LED 或 ILA）----
    //   ⚠ 不用层次引用去掏 u_ctrl 内部的 init_done（RTL 里是坏味道，也没有
    //     官方端口）。这两个信号足够表示"控制器现在什么状态"：
    //     accepting=1 表示已经过了上电 200us + 配置序列、且不在刷新窗口里。
    output wire                       sdram_accepting,   // 1 = 数据口能接单
    output wire                       sdram_busy
);

   wire                    sd_rd, sd_wr;
   wire [ADDR_W-1:0]       sd_addr;
   wire [data_digits-1:0]  sd_din, sd_dout;
   wire [data_digits/8-1:0] sd_din_be;
   wire                    sd_data_ready, sd_busy, sd_accepting;
   wire                    sd_cfg_we;
   wire [1:0]              sd_cfg_addr;
   wire [31:0]             sd_cfg_wdata, sd_cfg_rdata;

   //========================================================================
   // 控制器（派生自参考工程 rtl；本地改动见 sdram_32b.v 文件头的「来源与改动」）
   //========================================================================
   sdram_32b #(
      .FREQ       (FREQ),
      .DATA_WIDTH (data_digits)
   ) u_ctrl (
      .SDRAM_DQ   (SDRAM_DQ),
      .SDRAM_A    (SDRAM_A),
      .SDRAM_BA   (SDRAM_BA),
      .SDRAM_nCS  (SDRAM_nCS),
      .SDRAM_nWE  (SDRAM_nWE),
      .SDRAM_nRAS (SDRAM_nRAS),
      .SDRAM_nCAS (SDRAM_nCAS),
      .SDRAM_CLK  (SDRAM_CLK),
      .SDRAM_CKE  (SDRAM_CKE),
      .SDRAM_DQM  (SDRAM_DQM),

      .clk        (clk),
      .clk_sdram  (clk_sdram),
      .resetn     (~rst),

      .rd         (sd_rd),
      .wr         (sd_wr),
      .addr       (sd_addr),
      .din        (sd_din),
      .din_be     (sd_din_be),
      .dout       (sd_dout),
      .data_ready (sd_data_ready),
      .busy       (sd_busy),
      .accepting  (sd_accepting),

      .cfg_we     (sd_cfg_we),
      .cfg_addr   (sd_cfg_addr),
      .cfg_wdata  (sd_cfg_wdata),
      .cfg_rdata  (sd_cfg_rdata)
   );

   //========================================================================
   // 端口层次（从外到内）
   //   d_*  ：**窗口语义**（字节地址 + 非对齐可用）—— 与 ram_win_adapter 一致，
   //          这是 CPU 线性窗口要的口径（cpu_2bus_ver.v:118-121 按 byte_en 掩码、
   //          不做移位，移位必须由设备侧做）
   //   w_*  ：字级（对齐字 + 字节使能）—— 内部层次，也是 hsb_sdram 那套已测过的契约
   //   c_*  ：配置口
   //========================================================================
   wire                  w_valid, w_we, w_ready, w_done;
   wire [ADDR_W-1:0]     w_addr;          // 23 位：窗口内字地址（窗口 8MB = ADDR_W=23）
   // hsb_sdram 的 req_addr 是**总线宽度**的口（32 位，内部只取 [ADDR_W-1:0]），
   // 这里显式补 0 再连过去。隐式连接功能上等价（输入口高位补 0），但 iverilog
   // 会报 "Port 5 (req_addr) ... expects 32 bit(s), given 23"，所以写明白。
   wire [data_digits-1:0] w_addr_bus = {{(data_digits-ADDR_W){1'b0}}, w_addr};
   wire [data_digits-1:0] w_wdata, w_rdata;
   wire [data_digits/8-1:0] w_byte_en;
   wire [1:0]            w_status;

   hsb_sdram_win #(
      .data_digits (data_digits),
      .ADDR_W      (ADDR_W)
   ) u_win (
      .clk        (clk),
      .rst        (rst),
      .req_valid  (d_valid),
      .req_we     (d_we),
      .req_addr   (d_addr),
      .req_wdata  (d_wdata),
      .req_byte_en(d_byte_en),
      .req_rdata  (d_rdata),
      .req_ready  (d_ready),
      .req_done   (d_done),
      .status     (d_status),
      .w_valid    (w_valid),
      .w_we       (w_we),
      .w_addr     (w_addr),
      .w_wdata    (w_wdata),
      .w_byte_en  (w_byte_en),
      .w_rdata    (w_rdata),
      .w_ready    (w_ready),
      .w_done     (w_done)
   );

   hsb_sdram #(
      .data_digits (data_digits),
      .ADDR_W      (ADDR_W)
   ) u_data (
      .clk          (clk),
      .rst          (rst),
      .req_valid    (w_valid),
      .req_we       (w_we),
      .req_addr     (w_addr_bus),
      .req_wdata    (w_wdata),
      .req_byte_en  (w_byte_en),
      .req_rdata    (w_rdata),
      .req_ready    (w_ready),
      .req_done     (w_done),
      .status       (w_status),
      .sd_dout      (sd_dout),
      .sd_data_ready(sd_data_ready),
      .sd_busy      (sd_busy),
      .sd_accepting (sd_accepting),
      .sd_rd        (sd_rd),
      .sd_wr        (sd_wr),
      .sd_addr      (sd_addr),
      .sd_din       (sd_din),
      .sd_din_be    (sd_din_be)
   );

   hsb_sdram_cfg #(
      .data_digits (data_digits)
   ) u_cfg (
      .clk        (clk),
      .rst        (rst),
      .req_valid  (c_valid),
      .req_we     (c_we),
      .req_addr   (c_addr),
      .req_wdata  (c_wdata),
      .req_rdata  (c_rdata),
      .req_ready  (c_ready),
      .req_done   (c_done),
      .status     (c_status),
      .cfg_we     (sd_cfg_we),
      .cfg_addr   (sd_cfg_addr),
      .cfg_wdata  (sd_cfg_wdata),
      .cfg_rdata  (sd_cfg_rdata)
   );

   assign sdram_accepting = sd_accepting;
   assign sdram_busy      = sd_busy;

endmodule
