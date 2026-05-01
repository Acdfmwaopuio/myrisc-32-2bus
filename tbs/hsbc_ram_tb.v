module tb();
   reg clk = 0,
       rst = 0,
       valid = 0,
       we = 0;
   
   reg [31:0] addr = 0,
	      din = 0,
	      count = 0;
   wire [31:0] dout, dout2;
   reg [3:0]  byte_en = 0;
   wire	      done,ready;
   wire [1:0] stat;
      
   hsbc_ram ram(.clk(clk),
		.rst(rst),
		.req_addr(addr),
		.req_wdata(din),
		.req_rdata(dout),
		.req_byte_en(byte_en),
		.req_write(we),
		.req_valid(valid),
		.req_done(done),
		.req_ready(ready),
		.status(stat)
		);

   task nxclk;
      begin
	 clk = 1;
	 #100
	 clk = 0;
	 #100;
	 clk = 1;
	 #100;
      end
   endtask; // nxclk

   task print_stat;      
      $display("count=%x status=%d ready=%d done=%d valid=%d we=%d\ndin = %x dout=%x addr=%x\n", 
	       count, stat, ready, done, valid, we, din, dout, addr);
   endtask

   always@(posedge clk)count++;
      
   initial begin 
      $dumpfile("/tmp/wave.vcd");
      $dumpvars(0);
      print_stat;
      
      rst = 1;
      nxclk;
      print_stat;
    
      rst = 0;
      addr = 0;
      din = 32'h114514;
      we = 1;
      byte_en = 4'b1111;
      valid = 1;
      
      print_stat;
      nxclk;
      print_stat;
      
      nxclk;
      print_stat;

      valid = 0;
      nxclk;
      print_stat;

      we = 0;
      valid = 1;
      nxclk;
      print_stat;
      
      nxclk;
      print_stat;   
      
      $finish();
   end
   
endmodule
