`timescale 1ns / 1ps

module hsb_sdram #(
    parameter data_digits = 32,
    parameter ADDR_W      = 23
)(
    input  wire                       clk,
    input  wire                       rst,          // 高有效（与 soc_v2 的 rst 一致）

    // 握手总线从机口（命名/顺序与 devices/gpio_reg.v、hsbus_timer.v 一致）
    input  wire                       req_valid,
    input  wire                       req_we,       // 1 = 写
    input  wire [data_digits-1:0]     req_addr,     // 字节地址，取 [ADDR_W-1:0]
    input  wire [data_digits-1:0]     req_wdata,
    input  wire [data_digits/8-1:0]   req_byte_en,  // 写用；读忽略
    output wire [data_digits-1:0]     req_rdata,
    output wire                       req_ready,
    output wire                       req_done,
    output wire [1:0]                 status,       // 状态机状态（调试/监控用）

    // sdram_32b 逻辑侧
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

   // 命令派发：组合、单拍、且只在"控制器确实会受理"的那一拍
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
