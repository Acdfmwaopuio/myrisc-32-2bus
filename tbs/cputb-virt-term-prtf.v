`timescale 100ms/1ms   
module cputb();
   reg clk = 0, rst = 0;
   reg [31:0] count = 0;
   
   always #5 clk = ~clk;

   //soc实例化
   myrisc32_soc soc(
		   .clk(clk),
		   .rst(rst),
		   .exti(5'b0)
		   );
   
   //虚拟终端实例化(作为从机)
   virt_term vt(.clk(soc.usart1_clkout),
		.rst(rst),
		.tx(soc.usart1_tx),
		.rx(soc.usart1_rx)
		);
   
   assign soc.usart1_clkin = soc.usart1_clkout;

   //always@(posedge vt.vtr.is_done)
     //$write(vt.vtr.data_buffer);
      
   initial begin
      //for debug
      $dumpfile("/tmp/wave.vcd");
      $dumpvars(0);
      
      rst = 1;
      #10;
      rst = 0;
      
      $write("usart communicate start! \n");
      
      #34990;
      $finish();
   end

endmodule
