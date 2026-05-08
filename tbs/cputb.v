`timescale 1ns/1ps   
module cputb();
   reg clk = 0, rst = 0;
   reg [31:0] count = 0;
   myrisc32_soc soc(.clk(clk),
		    .rst(rst)
		    );
   wire prtf = soc.cu.mc.step == 0 &&
	soc.cu.mc.opcode != 0 &&
	soc.cu.req_ready;
   
   always@(negedge clk)begin
      count++;
      if(prtf)
      $display("clk_count=%d, pc_pointing=%x, instr=%x", 
	       count, soc.cu.pc.pointing, soc.cu.id.instruct);
   end
      
   always #5 clk = ~clk;
      
   initial begin
      $dumpfile("/tmp/wave.vcd");
      $dumpvars(0);
      rst = 1;
      #20;
      rst = 0;
      #27980;
      $finish();
   end
endmodule
