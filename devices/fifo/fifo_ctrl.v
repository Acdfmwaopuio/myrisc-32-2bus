module fifo_ctrl
(
 input [7:0]   wdata,
 output [7:0]  rdata,
 input	       req_wr, req_rd,
	       clk, rst,
 output	       is_full, is_empty,
 output [10:0] buf_remain
);

   reg [10:0] queue_head, queue_tail;


   assign buf_remain = 11'd2047 - (queue_tail - queue_head);

   assign is_full  = buf_remain == 11'b0;
   assign is_empty = queue_head == queue_tail;

   wire wr = req_wr && !is_full;
   wire rd = req_rd && !is_empty;

   
   // ⚠ 用非阻塞 `<=`：queue_head / queue_tail 又是 dualport_mem 的读/写地址，
   //   用阻塞 `++` 会让"本拍用的是旧地址还是新地址"取决于 always 块的执行顺序
   //   （同一 posedge 上未定义）。详见 dual_port_mem.v 的说明。
   always@(posedge clk)begin
      if(rst)begin
	 queue_head <= 0;
	 queue_tail <= 0;
      end else begin
	 if(rd) queue_head <= queue_head + 1'b1;
	 if(wr) queue_tail <= queue_tail + 1'b1;
      end
   end
   dualport_mem mem(.clk(clk),
		    .rst(rst),
		    //写端口
		    .addr1(queue_tail), //队尾写入
		    .din(wdata),
		    .we(wr), 
		    //读端口
		    .addr2(queue_head), //队首读出
		    .dout(rdata)		    	    
		    );
   
endmodule
