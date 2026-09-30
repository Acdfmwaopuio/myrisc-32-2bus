// 波特率**运行时可配**：位周期 = reload + 1 个 clk。
//
// 原来是 `parameter RELOAD`；改成输入端口，是为了让软件能写"分频寄存器" ——
// 综合之后 fmax 可能变（13.5MHz / 27MHz / 别的），固定的分频就会算错波特率，
// 而上板那一刻才发现就晚了。
//
// ⚠ 请在**空闲时**改 reload：帧中途改会让当前这一帧各位的宽度不一致。
module uart_tx_std_impl
  (
   input        clk,
   input        rst,

   input [15:0] reload,       // 位周期 = reload + 1 个 clk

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
              baud <= reload;
              bitn <= 4'h0;
              busy <= 1'b1;
              st   <= S_SHIFT;
           end
        end else begin
           if (baud == 16'h0) begin
              baud <= reload;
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
