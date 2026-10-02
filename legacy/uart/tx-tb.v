module tb;
   reg clk = 0, rst = 0;
   reg         req_valid = 0;
   reg         req_we    = 0;
   reg  [15:0] req_wdata = 0;
   reg  [7:0]  req_addr  = 0;
   wire        req_ready;
   wire        req_done;
   wire        tx;
   uart_tx utx(
	       .clk(clk), .rst(rst),	       
	       .req_valid(req_valid), .req_ready(req_ready), .req_we(req_we),
	       .req_wdata(req_wdata), .req_addr(req_addr),
	       .req_done(req_done), .tx(tx)
	       );
   
   always #5 clk = ~clk;
   initial begin
      $dumpfile("wave.vcd");
      $dumpvars(0);
      rst = 1;
      #10;
      rst = 0;
      
      #10; //发送数据
      req_addr = 0;
      req_wdata = 8'h78;
      req_we = 1;
      req_valid = 1;
      #10;
      req_valid = 0;
      #10;
      
      #10; //设定发送波特率
      req_addr = 2;
      req_wdata = 16;
      req_we = 1;
      req_valid = 1;
      #10;
      req_valid = 0;
      #10;
      
      #10; //发送
      req_addr = 1;
      req_wdata = 1;
      req_we = 1;
      req_valid = 1;
      #10;
      req_valid = 0;
      #10;
      #10000;
      
      $finish();
   end
endmodule
