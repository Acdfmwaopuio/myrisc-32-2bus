module uart_tx_std_impl
  #(
    parameter [15:0] RELOAD = 16'd233   // 位周期 = RELOAD+1 个 clk
    )
  (
   input        clk,
   input        rst,

   input        start,        // 一拍脉冲; 只在 !busy 时有效
   input  [7:0] data,

   output       tx,           // 空闲为高
   output reg   busy,         // 1 = 正在发一帧
   output reg   done          // 停止位结束的一拍脉冲
   );

   localparam S_IDLE  = 1'b0,
              S_SHIFT = 1'b1;

   reg        st;
   reg [15:0] baud;
   reg [3:0]  bitn;           // 已发出的位数 0..9 (0=起始位, 9=停止位)
   reg [9:0]  sh;             // {停止位, d7..d0, 起始位}; 从 sh[0] 开始发

   assign tx = sh[0];         // 单比特寄存器输出 —— 不会有组合毛刺

   always @(posedge clk)
     if (rst) begin
        st   <= S_IDLE;
        sh   <= 10'h3FF;      // 全 1 -> tx 为高(空闲)
        baud <= 16'h0;
        bitn <= 4'h0;
        busy <= 1'b0;
        done <= 1'b0;
     end else begin
        done <= 1'b0;         // 默认是脉冲

        if (st == S_IDLE) begin
           sh <= 10'h3FF;     // 空闲线上保持高
           if (start) begin
              sh   <= {1'b1, data, 1'b0};   // 停止位 | 8 个数据位 | 起始位
              baud <= RELOAD;
              bitn <= 4'h0;
              busy <= 1'b1;
              st   <= S_SHIFT;
           end
        end else begin
           if (baud == 16'h0) begin
              baud <= RELOAD;
              sh   <= {1'b1, sh[9:1]};      // 本位发完, 换下一位
              if (bitn == 4'd9) begin        // 停止位也发完了
                 st   <= S_IDLE;
                 busy <= 1'b0;
                 done <= 1'b1;
              end else
                 bitn <= bitn + 4'h1;
           end else
              baud <= baud - 16'h1;
        end
     end

endmodule
