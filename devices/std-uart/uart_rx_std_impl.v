//=============================================================================
// uart_rx_std_impl.v -- 自由运行的字节接收器（不需要"武装"）
//
// 为什么需要它
// ------------
//   devices/uart/uart-rx.v 是"单次触发"的: 每收一个字节都要重写 addr1=1 重新
//   武装, 而且 status 1 用的是电平检测 `if(!rx_s)`。于是"帧基准"是**武装那一刻**
//   而不是起始位下降沿 —— DM 只能在上一字节收完(status 13)之后才重新武装, 所以
//   每个字节的基准都比真正的起始位晚 L 拍, 且**逐字节累积**: 收第 k 个字节时
//   偏移 ≈ k*L。实测 L≈43 拍(RELOAD=63), 10 字节的帧到第 3~5 字节采样就跨位了。
//   实测波形: 发 10 字节, DM 收到 0x20 0x92 0x80 0x40 0xa0 ... 而 P_GOT 的间隔
//   是 683 拍(字节本身只有 640 拍)。
//
//   这不是 L 大不大的问题: 只要"重新武装"这个动作本身有延迟, 偏移就一定会累积;
//   背靠背的多字节帧结构上就收不了。所以这里不用"武力解决 L", 而是改成
//   **自由运行**: 接收器一直盯着 rx 线, 每收满一帧就吐一个 valid 脉冲。
//
// 顺带把 uart-rx.v 待做的两处硬化一起做了(见 doc 讨论):
//   * 两级同步器
//   * 起始位下降沿检测 + 半比特处回验(毛刺会被判掉, 不会起假帧)
//   * 停止位检查(帧错误不外送)
//
// 位置与定位
// ----------
//   本文件是 devices/std-uart 里两个"标准实现"之一(另一个是 uart_tx_std_impl.v),
//   引脚级接口(start/data/done、rx/data/valid), 不和握手总线从机耦合。
//   它与 devices/uart/uart-rx.v 是**两套独立实现**: 互相不依赖, 本文件也不改动
//   后者。模块名带 _std_impl 后缀, 正是为了能和 devices/uart 的 uart_rx 同时
//   编进同一份设计而不重名。
//=============================================================================
`timescale 1ns/1ps
module uart_rx_std_impl
  #(
    parameter [15:0] RELOAD = 16'd233   // 位周期 = RELOAD+1 个 clk
    )
  (
   input  clk,
   input  rst,
   input  rx,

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
                     baud <= {1'b0, RELOAD[15:1]};   // 走半个位周期
                     st   <= S_HALF;
                  end

          // 半比特处: 起始位必须仍然是低。是毛刺就丢掉, 不产生任何字节。
          S_HALF: if (baud == 16'h0) begin
                     baud <= RELOAD;
                     bitn <= 3'h0;
                     if (rx_s) st <= S_IDLE;          // 毛刺, 放弃
                     else      st <= S_DATA;
                  end else
                     baud <= baud - 16'h1;

          // 8 个数据位, LSB 先。每个比特中央采一次。
          S_DATA: if (baud == 16'h0) begin
                     baud <= RELOAD;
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
