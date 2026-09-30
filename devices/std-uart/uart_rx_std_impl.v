// 波特率**运行时可配**：位周期 = reload + 1 个 clk（见 uart_tx_std_impl.v 顶部
// 关于"为什么从 parameter 改成输入端口"的说明）。
//
// ⚠ 请在**空闲时**改 reload：帧中途改会让当前这一帧的位宽不一致。
module uart_rx_std_impl
  (
   input  clk,
   input  rst,
   input  rx,
   input  [15:0] reload,       // 位周期 = reload + 1 个 clk

   output reg [7:0] data,
   output reg       valid              // 一拍脉冲, 与 data 同时有效
   );

   localparam S_IDLE = 2'd0,
              S_HALF = 2'd1,
              S_DATA = 2'd2,
              S_STOP = 2'd3;

   // 两级同步 + 边沿检测
   //   rx_d0 = 1 拍延迟(当前), rx_d1 = 2 拍延迟(上一拍)
   //   下降沿 = 上一拍还是高、这一拍已经低 = rx_d1 & ~rx_d0
   //   （写反成 ~rx_d0 & rx_d1 之类会永远不成立, 这里踩过一次）
   reg  rx_d0, rx_d1;
   wire rx_s    = rx_d0;
   wire rx_fall = rx_d1 & ~rx_d0;

   reg [15:0] baud;
   reg [2:0]  bitn;
   reg [7:0]  sh;
   reg [1:0]  st;

   always @(posedge clk)
     if (rst) begin
        rx_d0 <= 1'b1;  rx_d1 <= 1'b1;
        baud  <= 16'h0; bitn  <= 3'h0; sh <= 8'h0;
        data  <= 8'h0;  valid <= 1'b0; st <= S_IDLE;
     end else begin
        rx_d0 <= rx;
        rx_d1 <= rx_d0;
        valid <= 1'b0;                  // 默认是脉冲

        case (st)
          // 空闲: 等起始位下降沿。自由运行, 不需要任何"武装"动作,
          //       所以基准永远是真正的下降沿, 不会像单次触发那样逐字节漂移。
          S_IDLE: if (rx_fall) begin
                     baud <= {1'b0, reload[15:1]};   // 走半个位周期
                     st   <= S_HALF;
                  end

          // 半比特处: 起始位必须仍然是低。是毛刺就丢掉, 不产生任何字节。
          S_HALF: if (baud == 16'h0) begin
                     baud <= reload;
                     bitn <= 3'h0;
                     if (rx_s) st <= S_IDLE;          // 毛刺, 放弃
                     else      st <= S_DATA;
                  end else
                     baud <= baud - 16'h1;

          // 8 个数据位, LSB 先。每个比特中央采一次。
          S_DATA: if (baud == 16'h0) begin
                     baud <= reload;
                     sh   <= {rx_s, sh[7:1]};         // 移位后 sh[i] = d(i)
                     if (bitn == 3'd7) st   <= S_STOP;
                     else              bitn <= bitn + 3'h1;
                  end else
                     baud <= baud - 16'h1;

          // 停止位中央: 必须为高, 否则是帧错误, 不往外送
          S_STOP: if (baud == 16'h0) begin
                     if (rx_s) begin
                        data  <= sh;
                        valid <= 1'b1;
                     end
                     st <= S_IDLE;
                  end else
                     baud <= baud - 16'h1;

          default: st <= S_IDLE;
        endcase
     end

endmodule
