module tb();
   reg clk = 0, rst = 0, 
       req_we = 0, req_valid = 0,
       clk_sw = 1;
   reg [7:0] req_wdata = 0, req_addr = 0;
   wire [7:0] req_rdata;
   wire	      loopback;
   wire	      loclk;
      
   usart_ctrl uc(.clk(clk),
		 .rst(rst),
		 .req_we(req_we),
		 .req_valid(req_valid),
		 .req_wdata(req_wdata),
		 .req_rdata(req_rdata),
		 .req_addr(req_addr),
		 .tx(loopback),
		 .rx(loopback),
		 .clk_out(loclk),
		 .clk_in(loclk)
		 );
   
   wire	     req_done = uc.req_done;
   
   always #5 clk = ~clk;
   initial begin
      $dumpfile("/tmp/wave.vcd");
      $dumpvars(0);      
      rst = 1;
      #20;
      
      rst = 0;

      //inclk sw
      req_we = 1;
      req_valid = 1;
      req_wdata = 8'h1;
      req_addr = 8'h1;
      #120;
      req_valid = 0;
      req_addr = 8'h0;
      #20;
      
      req_addr = 8'h0; 
      //tx test
      req_we = 1;
      req_valid = 1;
      req_wdata = 8'h78;
      #120;
      req_valid = 0;
      #20;

      //rx test
      req_we = 0;
      req_valid = 1;
      #120;
      req_valid = 0;
      #20;
      
      //read sw
      req_we = 0;
      req_valid = 1;
      req_addr = 8'h1;
      #120;
      req_valid = 0;
      #20;
      
      $finish();
   end
endmodule
