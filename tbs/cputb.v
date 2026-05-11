`timescale 100us/10us 
module cputb();
   reg clk = 0, rst = 0;
   reg [31:0] count = 0;
   myrisc32_soc soc(.clk(clk),
		    .rst(rst)
		    );

   wire prtf = soc.cu.req_ready &&
	soc.cu.mc.step == 0 && soc.cu.mc.opcode != 0;
   
   always@(posedge prtf)
       $display("clk_count=%d, pc_pointing=%x, instr=%x", 
	       count, soc.cu.pc.pointing, soc.cu.id.instruct);
   
   always@(posedge clk)begin
      count++;
   end
      
   always #5 clk = ~clk;
      
   initial begin
      $dumpfile("/tmp/wave.vcd");
      $dumpvars(0);
      rst = 1;
      #20;
      rst = 0;
      #29980;
      $finish();
   end
endmodule
