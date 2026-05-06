module usart_tx
  (
   input	    inclk, exclk,
		    rst, clk_sw,
   
   input	    req_we, req_valid,
   input [7:0]	    req_wdata,
   output	    req_ready, req_done,

   output	    clk_out,
   output reg	    tx,
   
   output reg [3:0] status
);
   localparam stat_ready = 0,
	      stat_start = stat_ready + 1,
	      stat_d0 = stat_start + 1,
	      stat_fin = stat_d0 + 8,
	      stat_done = stat_fin + 1;
   reg [7:0]  data_buffer;
   wire	      clk = clk_sw ? exclk : inclk;
      
   wire is_data_tx = status > stat_start && status < stat_fin;
      
   assign req_ready = status == stat_ready;
   assign req_done = status == stat_done;
   
   always@(*) //tx状态机
     case(status)
       stat_ready: tx = 1;
       stat_start: tx = 0;
       stat_fin: tx = 1;
       default:
	 if(is_data_tx)tx = data_buffer[0];
	 else tx = 1;
     endcase
   assign clk_out = ~clk;
         
   //状态逻辑
   always@(posedge clk)begin
      if(rst)status = 0;
      case(status)
	stat_ready: if(req_valid && req_we)status = stat_start;
	stat_start: status = stat_d0;
	stat_fin: status = stat_done;
	stat_done: if(!req_valid)status = stat_ready;
	default:begin
	   if(is_data_tx)status++;
	   else status = 0;
	end	  
      endcase // case (status)
   end
   //数据逻辑
   always@(posedge clk)begin
      if(rst)data_buffer = 0;
      else 
	case(status)
	  stat_ready:
	    if(req_valid && req_we)data_buffer = req_wdata;
	    else data_buffer = 0;
	  stat_done: data_buffer = 0;
	  default:
	    if(is_data_tx) data_buffer = data_buffer >> 1;
	endcase 
   end // always@ (posedge clk)
   
`ifdef usart1_tty_rx //接收usart1的输出
   always@(posedge req_ready)$write("%c", data_buffer);
`endif
endmodule
