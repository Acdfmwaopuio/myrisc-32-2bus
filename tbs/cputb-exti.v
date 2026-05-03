`timescale 1ns/1ps   
module cputb_exti();
   reg clk = 0, rst = 0;
   reg [31:0] count = 0;

   always@(posedge clk)begin
      count++;
      $write("cyc=%d\n", count);
   end
      
   myrisc32_soc soc(.clk(clk),
		    .rst(rst),
		    .exti({4'b0,1'b1})
		    );
   
   always #5 clk = ~clk;
      
   initial begin
      $dumpfile("/tmp/wave.vcd");
      $dumpvars(0);
      rst = 1;
      #20;
      rst = 0;
      #2000;
      $finish();
   end
endmodule
