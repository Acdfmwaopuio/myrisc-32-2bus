module tb();
   reg clk = 0, rst = 0, 
       req_we = 0, req_valid = 0,
       clk_sw = 1;
   reg [7:0] req_wdata = 0;
   wire [7:0] req_rdata;
   wire	      loopback;
      
   usart_tx utx(.clk(clk),
		.rst(rst),
		.req_we(req_we),
		.req_valid(req_valid && req_we),
		.req_wdata(req_wdata),
		.tx(loopback)
		);

   usart_rx urx(.rst(rst),
		.internal_clk(clk),
		.external_clk(utx.clk_out),
		.req_we(req_we),
		.req_valid(req_valid && !req_we),
		.req_rdata(req_rdata),
		.clk_sw(clk_sw),
		.rx(loopback)
		);
   wire	     req_done = req_we ? utx.req_done : urx.req_done;
   
   always #5 clk = ~clk;
   initial begin
      $dumpfile("/tmp/wave.vcd");
      $dumpvars(0);
      
      rst = 1;
      #20;
      
      //tx test
      rst = 0;
      req_we = 1;
      req_valid = 1;
      req_wdata = "h";
      #120;
      req_valid = 0;
      #20;

      //rx test
      req_we = 0;
      req_valid = 1;
      #120;
      req_valid = 0;
      #20;
      
      $finish();
   end
endmodule
