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

   
   localparam out_file = "/tmp/virt_term_out";
   integer    fd, wr_cnt = 0;
   always@(posedge is_done)begin
      if(fd)begin
	 $fwrite(fd, "%c", data_buffer);        
	 $fflush(fd);
      end
      wr_cnt++;
   end

   initial begin
      $display("USART 输出 -> %s", out_file);
      fd = $fopen(out_file, "w");
   end
      
endmodule
