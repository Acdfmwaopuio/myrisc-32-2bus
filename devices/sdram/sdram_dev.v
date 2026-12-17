`timescale 1ns / 1ps

module sdram_dev #(
    parameter data_digits = 32,
    parameter FREQ        = 27_000_000,
    parameter ADDR_W      = 23
)(
    input  wire                       clk,
    input  wire                       clk_sdram,   // clk 的 180° 相移
    input  wire                       rst,         // 高有效

    // 数据口（握手总线从机）
    input  wire                       d_valid,
    input  wire                       d_we,
    input  wire [data_digits-1:0]     d_addr,
    input  wire [data_digits-1:0]     d_wdata,
    input  wire [data_digits/8-1:0]   d_byte_en,
    output wire [data_digits-1:0]     d_rdata,
    output wire                       d_ready,
    output wire                       d_done,
    output wire [1:0]                 d_status,

    // 配置口（握手总线从机）
    input  wire                       c_valid,
    input  wire                       c_we,
    input  wire [data_digits-1:0]     c_addr,
    input  wire [data_digits-1:0]     c_wdata,
    output wire [data_digits-1:0]     c_rdata,
    output wire                       c_ready,
    output wire                       c_done,
    output wire [1:0]                 c_status,

    // 颗粒引脚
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

   /* 控制器（派生自参考工程 rtl；本地改动见 sdram_32b.v 文件头的「来源与改动」） */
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
