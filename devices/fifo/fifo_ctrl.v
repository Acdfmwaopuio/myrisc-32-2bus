module fifo_ctrl
(
 input [7:0]  wdata,
 output [7:0] rdata,
 input	      req_wr, req_rd,
	      clk, rst,
 output	      is_full, is_empty
);

   reg [10:0] queue_head, queue_tail;

   // ⚠ 这里必须写成 `queue_tail + 1'b1`（11 位自决定宽度，会自然回绕到 0）。
   //   写成 `queue_tail + 1` 的话，1 是 32 位整数，比较会扩成 32 位，于是
   //   tail == 2047 时 queue_tail+1 == 2048，而 queue_head 最大 2047，
   //   is_full **永远不为真** —— 队尾一回绕就会把满判成空，数据全丢。
   assign is_full  = queue_head == (queue_tail + 1'b1);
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
