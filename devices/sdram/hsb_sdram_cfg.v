`timescale 1ns / 1ps

module hsb_sdram_cfg #(
    parameter data_digits = 32
)(
    input  wire                     clk,
    input  wire                     rst,

    // 握手总线从机口
    input  wire                     req_valid,
    input  wire                     req_we,
    input  wire [data_digits-1:0]   req_addr,
    input  wire [data_digits-1:0]   req_wdata,
    output reg  [data_digits-1:0]   req_rdata,
    output wire                     req_ready,
    output wire                     req_done,
    output wire [1:0]               status,

    // sdram_32b 配置口
    output wire                     cfg_we,
    output wire [1:0]               cfg_addr,
    output wire [31:0]              cfg_wdata,
    input  wire [31:0]              cfg_rdata
);

   localparam st_ready = 2'd0,
              st_wait  = 2'd1,   // 只在读时用：等 cfg_rdata 的寄存输出到位
              st_done  = 2'd2;

   wire [2:0] idx    = req_addr[4:2];      // 8 个槽
   wire       idx_hi = (idx > 3'd3);       // 未实现槽（0x10..0x1C）

   reg [1:0]              status_r;
   reg [1:0]              addr_r;          // 读：把地址保持到下一拍
   reg                    idx_hi_r;

   assign status  = status_r;
   assign req_done  = (status_r == st_done);
   assign req_ready = (status_r == st_ready);

   // cfg_addr：空闲拍直接引请求地址（好让控制器在这一拍就把读数据准备好），
   // 非空闲拍用锁存值保持住。
   assign cfg_addr  = (status_r == st_ready) ? idx[1:0] : addr_r;
   assign cfg_wdata = req_wdata;
   // 写脉冲：组合、单拍、只在真正命中的槽上。未实现槽写忽略。
   assign cfg_we    = (status_r == st_ready) && req_valid && req_we && !idx_hi;

   always @(posedge clk)
     if (rst) begin
        status_r  <= st_ready;
        addr_r    <= 2'd0;
        idx_hi_r  <= 1'b0;
        req_rdata <= {data_digits{1'b0}};
     end else
       case (status_r)
          st_ready:
            if (req_valid) begin
               addr_r   <= idx[1:0];
               idx_hi_r <= idx_hi;
               if (req_we) status_r <= st_done;        // 写：1 拍
               else        status_r <= st_wait;        // 读：还要等寄存输出
            end

          st_wait: begin
             // 读：cfg_rdata 此刻已经是 addr_r 对应的值（控制器上一沿更新的）
             req_rdata <= idx_hi_r ? {data_digits{1'b0}} : cfg_rdata;
             status_r  <= st_done;
          end

          st_done:
            if (!req_valid) status_r <= st_ready;

          default: status_r <= st_ready;
       endcase

endmodule
