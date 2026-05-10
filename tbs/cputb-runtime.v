`timescale 1us/1ps   
module cputb();
   reg clk = 0, rst = 0;
   reg [31:0] count = 0;
   reg clk_4800 = 0;
   reg [1:0] baud_cnt = 0;
   
   // 19200 Hz 系统时钟（半周期 ≈ 26.0417 µs）
   always #26.0417 clk = ~clk;
   
   // 19200 ÷ 4 = 4800 Hz USART 波特时钟
   always @(posedge clk) begin
      if (~baud_cnt) clk_4800 <= ~clk_4800;
      baud_cnt++;
   end
   
   myrisc32_soc soc(
		   .clk(clk),
		   .rst(rst),
		   .exti(5'b0)
		   );
  
   // 4800 Hz 时钟接入 usart1 外部时钟接口
   assign soc.nb.uc1.clk_in = clk_4800;

   initial begin
      rst = 1;
      #20;
      rst = 0;
   end
endmodule
