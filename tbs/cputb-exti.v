`timescale 1ns/1ps   
module cputb();
   reg clk = 0, rst = 0;
   reg [31:0] count = 0;

   always@(posedge clk)begin
      count++;
      $write("cyc=%d\n", count);
   end
      
   cpu_main cpu(.clk(clk),
		.rst(rst),
		.exreq_done(1'b0),
		.exreq_rdata(32'b0),
		.exreq_ready(1'b0),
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
