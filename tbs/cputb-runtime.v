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
   assign soc.usart1_clkin = soc.usart1_clkout;

   always@(posedge soc.nb.uc1.urx.req_ready)
     $write("%c", soc.nb.uc1.urx.data_buffer);
  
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
