`timescale 100ms/1ms   
module cputb();
   reg clk = 0, rst = 0;
   reg [31:0] count = 0;
   
   always #5 clk = ~clk;
   
   myrisc32_soc soc(
		   .clk(clk),
		   .rst(rst),
		   .exti(5'b0)
		   );

   wire loopback = soc.usart1_tx;
   assign soc.usart1_rx = loopback;

   // 收到一个字节就往 stdout 吐。⚠ 层次路径随设备替换改过：旧 usart_ctrl 里是
   // `uc1.urx.req_ready` + `data_buffer`，现在 uart_dev 里的 urx 是
   // uart_rx_std_impl，对应的是 `valid`（一拍脉冲）+ `data`。
   always@(posedge soc.uc1.urx.valid)
     $write("%c", soc.uc1.urx.data);
  
   initial begin
      //$dumpfile("/tmp/wave.vcd");
      //$dumpvars(0);
      
      rst = 1;
      #10;
      rst = 0;
      
      $write("rx recive: \n");
      //#34990;
      //$finish();
   end

endmodule
