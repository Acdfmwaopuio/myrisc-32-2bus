module bus_reg_slice #(
   parameter AW = 32,
   parameter DW = 32,
   parameter BW = 4
)(
   input               clk, rst,

   // 上游（主机）：CPU / DM / DMA
   input               u_req_valid,
   input               u_req_we,
   input  [AW-1:0]     u_req_addr,
   input  [DW-1:0]     u_req_wdata,
   input  [BW-1:0]     u_req_byte_en,
   output              u_req_ready,
   output              u_req_done,
   output [DW-1:0]     u_req_rdata,
   output              u_req_nodev,
   output              u_req_viol,

   // 下游（从机）：北桥的一个主机口
   output              d_req_valid,
   output              d_req_we,
   output [AW-1:0]     d_req_addr,
   output [DW-1:0]     d_req_wdata,
   output [BW-1:0]     d_req_byte_en,
   input               d_req_ready,
   input               d_req_done,
   input  [DW-1:0]     d_req_rdata,
   input               d_req_nodev,
   input               d_req_viol
);

   localparam S_IDLE = 2'd0,
              S_HOLD = 2'd1,
              S_REQ  = 2'd2,
              S_DONE = 2'd3;

   reg [1:0]    state = S_IDLE;

   // 锁存的请求（前推侧）
   reg [AW-1:0] a_r;
   reg [DW-1:0] w_r;
   reg          we_r;
   reg [BW-1:0] ben_r;

   // 锁存的响应（回推侧）
   reg [DW-1:0] rdata_r;
   reg          nodev_r, viol_r;

   assign u_req_ready = (state == S_IDLE) || ((state == S_DONE) && !u_req_valid);
   assign u_req_done  = (state == S_DONE);
   assign u_req_rdata = rdata_r;
   assign u_req_nodev = nodev_r;
   assign u_req_viol  = viol_r;

   // 下游看到的
   assign d_req_valid   = (state == S_REQ);
   assign d_req_we      = we_r;
   assign d_req_addr    = a_r;
   assign d_req_wdata   = w_r;
   assign d_req_byte_en = ben_r;

   always @(posedge clk)
     if (rst) begin
        state   <= S_IDLE;
        a_r     <= {AW{1'b0}};
        w_r     <= {DW{1'b0}};
        we_r    <= 1'b0;
        ben_r   <= {BW{1'b0}};
        rdata_r <= {DW{1'b0}};
        nodev_r <= 1'b0;
        viol_r  <= 1'b0;
     end else
       case (state)
          // 主机抬 valid（此刻 u_req_ready=1）→ 锁存请求。
          // 顺便看一眼从机忙不忙：闲着就直接发，忙才去 S_HOLD 等（省一拍）。
          S_IDLE: if (u_req_valid) begin
             a_r   <= u_req_addr;
             w_r   <= u_req_wdata;
             we_r  <= u_req_we;
             ben_r <= u_req_byte_en;
             state <= d_req_ready ? S_REQ : S_HOLD;
          end

          // ⚠ 等从机 ready 才发 valid —— 从机可能还在上一笔的 S_DONE 里。
          //   这一步是"对称寄存器片"和"单向打拍"的分水岭。
          //   （单周期/空闲从机会在 S_IDLE 里被上面那次采样直接放过去，不进这里。）
          S_HOLD: if (d_req_ready) state <= S_REQ;

          // 发 valid，等 done。done 一到就把 rdata/nodev/viol 一起锁下来，
          // 保证主机在 S_DONE 看到它们时是**同一笔**的。
          S_REQ: if (d_req_done) begin
             rdata_r <= d_req_rdata;
             nodev_r <= d_req_nodev;
             viol_r  <= d_req_viol;
             state   <= S_DONE;
          end

          // 等主机撤 valid（协议要求）才回 IDLE，否则下一笔会看到上一笔的电平
          S_DONE: if (!u_req_valid) state <= S_IDLE;

          default: state <= S_IDLE;
       endcase

endmodule
