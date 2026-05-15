// 虚拟终端 TX：从 /tmp/virt_term_in 非阻塞读取输入数据，通过串行协议发送给 CPU
// 使用 VPI 模块 $try_read_fifo 实现非阻塞 FIFO/文件读取（O_NONBLOCK + poll）
// 外部输入：echo "text" >> /tmp/virt_term_in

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
   integer    rd_ch;

   wire [2:0] pos = status - st_d0;
   
   reg	fifo_valid;//读到的数据标志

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

   //数据逻辑 — 使用 VPI $try_read_fifo 非阻塞读取
   always@(negedge clk)begin
      if(rst)begin
	 fifo_valid = 0;
	 data_buffer = 0;
      end else
	case(status)
	  
	  st_ready:begin
	     rd_ch = $try_read_fifo;  // VPI: 有数据返回 byte (0-255), 无数据返回 -1
	     if (rd_ch >= 0) begin
		data_buffer = rd_ch[7:0];
		fifo_valid = 1;
	     end
	  end

	  st_done: data_buffer = 0;
	  default:begin
	     fifo_valid = 0;
	  end
	endcase // case (status)
   end

endmodule
