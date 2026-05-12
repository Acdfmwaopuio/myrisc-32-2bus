module virt_term_rx
  (
    input clk, rx, rst
   );
   reg [3:0] status;
   localparam st_ready = 0, st_d0 = st_ready + 1,
	      st_done = st_d0 + 8;
   wire	      is_rxd = status > st_ready && status < st_done;
   
   reg [7:0]  data_buffer;
   always@(negedge clk)begin
      if(rst)begin
	 data_buffer = 0;
	 status = 0;
      end
      case(status)
	st_ready: if(!rx)status = st_d0;
	st_done: if(rx)status = st_ready;
	default: 
	  if(is_rxd)status++;
	  else status = 0;
      endcase
   end

   wire [2:0] pos = status - st_d0;
   wire is_done = status == st_done;
   always@(posedge clk)begin
      if(is_rxd)data_buffer[pos] = rx;
      //自动清除变为无用的数据
      if(is_done)data_buffer = 0;
   end

   
   localparam fifo_file = "devices/virt-usart-term/out";
   integer    fd, wr_res, wr_cnt = 0;
   always@(posedge is_done)begin
      //桥接到fifo输出而不是立即输出
      if(fd)begin
	 $fwrite(fd, "%c", data_buffer);        
	 $fflush(fd);
      end
`ifdef test         
      $write("%c", data_buffer);
`endif
      wr_cnt++;
   end

   initial begin
      $display("等待虚拟USART接收...");
      fd = $fopen(fifo_file, "w");
      if (!fd) begin
         $display("错误：无法打开 %s，请先运行 mkfifo %s", 
		  fifo_file, fifo_file);
         $finish;
      end
   end
      
endmodule
