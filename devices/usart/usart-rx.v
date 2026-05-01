module usart_rx
  (
   input	    internal_clk, rst,
   //mem interface
   input	    req_we,
		    req_valid,
   output reg [7:0] req_rdata, 
   output	    req_ready,
   output reg	    req_done,
   //usart interface
   input	    external_clk,
		    clk_sw,
		    rx,
   output reg	    rx_req
   );
   
   localparam stat_ready = 0,
	      stat_d0 = stat_ready + 1,
	      stat_rx_fin = stat_d0 + 8;
   
   reg [7:0] data_buffer;
   reg [3:0] status;

   assign req_ready = status == stat_rx_fin;//接收数据完毕
   
   //默认设置为内部时钟模式
   wire	     clk = clk_sw ? external_clk : internal_clk;
   
   wire	      is_rx_stat = status > stat_ready &&
	      status < stat_rx_fin;

   //注意： 因为usart规定了上升沿采样，所以我使用和其他组件相反的更新边沿
   //内存接口逻辑
   always@(posedge internal_clk)begin
      case(status)
	//只有在传输状态结束或者预备态的时候可读取
	stat_ready, stat_rx_fin: 
	  if(req_valid && !req_we)begin
	     req_rdata = data_buffer;
	     req_done = 1;
	  end
	default: begin
	   req_rdata = 0;
	   req_done = 0;
	end
      endcase 
   end

   //帧开始边沿检测，会丢弃错过的帧
   always@(negedge rx)
     if(status == stat_ready)rx_req = 1;
     else rx_req = 0;

   //状态更新逻辑,下降沿，防止时钟竞争
   always@(negedge clk)begin
      if(rst)status = 0;
      case(status)
	stat_ready: 
	  if(rx_req && !req_valid)status = stat_d0; //start rx
	stat_rx_fin: 
	   if(req_valid == 0)status = stat_ready;
	default: 
	  if(is_rx_stat)status++;
	  else status = stat_ready;
      endcase // case (status)
   end // always@ (posedge clk)

   //数据更新逻辑,上升沿采样  
   always@(posedge clk)begin
      if(rst)data_buffer = 0;
      else
	case(status)
	  //有新请求且未被读取则清空
	  stat_ready: if(rx_req && !req_valid)
	    data_buffer = 0;
	  default:
	    if(is_rx_stat)
	      data_buffer[status - stat_d0] = rx;
	endcase // case (status)
   end
endmodule
