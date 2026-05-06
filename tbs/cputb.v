`timescale 1ns/1ps   
module cputb();
   reg clk = 0, rst = 0;
   reg [31:0] count = 0;
   myrisc32_soc soc(.clk(clk),
		    .rst(rst)
		    );

   always@(posedge clk)begin
      count++;
      if(soc.cu.mc.step == 0 &&
	 soc.cu.mc.opcode != 0)
      $display("count=%d, pc=%d", 
	       count, soc.cu.pc.pointing);
   end
      
   always #5 clk = ~clk;
      
   initial begin
      $dumpfile("/tmp/wave.vcd");
      $dumpvars(0);
      rst = 1;
      #20;
      rst = 0;
      #9980;
      $finish();
   end
endmodule
