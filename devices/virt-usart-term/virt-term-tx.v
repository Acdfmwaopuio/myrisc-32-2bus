module virt_term_tx
  (
    input      clk, rst,
    output reg tx
   );
   reg [3:0] status;
   localparam st_ready = 0 , st_start = st_ready + 1, 
	      st_d0 = st_start + 1, st_done = st_d0 + 8;
   wire	      is_txd = status > st_start && status < st_done;
   
   reg [7:0]  data_buffer;

   wire [2:0] pos = status - st_d0;
   
   reg	fifo_valid;//fifo还有数据被读出

   //tx赋值逻辑
   always@(*)
     case(status)
       st_ready: tx = 1;
       st_start: tx = 0;
       default:
	 if(is_txd)tx = data_buffer[pos];
	 else tx = 0;
       st_done: tx = 1;
   endcase

   //状态逻辑
   always@(posedge clk)begin
      if(rst)status = 0;
      else
	case(status)
	  st_ready: if(fifo_valid)status = st_start;
	  st_start: status = st_d0;
	  default: 
	    if(is_txd)status++;
	    else status = 0;
	  st_done: status = st_ready;
	endcase
   end

   wire is_ready = status == st_ready;
   
   localparam fifo_file = "devices/virt-usart-term/in";
   integer    fd = 0, rd_res = 0, rd_cnt = 0;

   //数据逻辑
   always@(negedge clk)begin
      if(rst)begin
	 fifo_valid = 0;
	 data_buffer = 0;
      end else
	case(status)
	  
	  st_ready:begin
	     rd_res = $fscanf(fd, "%c", data_buffer);
	     case(rd_res)
	       1:begin // 成功读取到一个字符,设置标志
		  fifo_valid = 1;
		  rd_cnt = rd_cnt + 1;
		  $write("%c", data_buffer);
	       end 
	       -1:begin // 可能是读到文件末尾，但是不应该因此结束仿真
	       end
	       default:;
	     endcase // case (rd_res)
	  end // case: st_ready

	  st_done: data_buffer = 0;
	  default:begin
	     fifo_valid = 0;
	  end
	endcase // case (status)
   end

   always@(posedge rst) begin
      $display("等待虚拟终端发送...");
      fd = $fopen(fifo_file, "r");
      if (!fd) begin
         $display("错误：无法打开 %s，请先运行 mkfifo %s", 
		  fifo_file, fifo_file);
         $finish;
      end
   end
   
endmodule
