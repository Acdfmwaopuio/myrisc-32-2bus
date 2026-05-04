`timescale 1ns/1ps   
module cputb();
   reg clk = 0, rst = 0;
   reg [31:0] count = 0;

   always@(posedge clk)begin
      count++;
      $display("count=%d", count);
   end
   
   myrisc32_soc soc(.clk(clk),
		    .rst(rst)
		    );
   
   always #5 clk = ~clk;
      
   initial begin
      $dumpfile("/tmp/wave.vcd");
      $dumpvars(0);
      rst = 1;
      #20;
      rst = 0;
      #3980;
      $finish();
   end
endmodule
