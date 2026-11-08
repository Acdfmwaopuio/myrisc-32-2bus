module usart_rx
  (
   input	internal_clk, rst,
   //mem interface
   input	req_we,
		req_valid,
   output [7:0]	req_rdata, 
   output	req_ready,
   output	req_done,
   //usart interface
   input	external_clk,
		clk_sw,
		rx,
   `ifdef test //为了正确仿真应该这样
   output reg	rx_req = 0
   `else //现实中不存在初始值
   output reg	rx_req
   `endif
   );
   
   localparam stat_ready = 0,
	      stat_d0 = stat_ready + 1,
	      stat_rx_fin = stat_d0 + 8;
   
   reg [7:0] data_buffer;
   reg [3:0] status;

   assign req_ready = 1; //随时都可以读，但是空的话读出0
   
   //默认设置为内部时钟模式
   wire	     clk = clk_sw ? external_clk : internal_clk;
   
   wire	      is_rx_stat = status > stat_ready &&
	      status < stat_rx_fin;
      
   wire	      ff_we = status == stat_rx_fin;

   //内存接口逻辑
   reg[1:0] mem_stat;
   localparam mstat_ready = 0,
	      mstat_rd_waitdone = mstat_ready + 1,
	      mstat_rd_consume = mstat_rd_waitdone + 1,
	      mstat_rd_fin = mstat_rd_consume + 1;
   
   wire	      ff_rd = mem_stat == mstat_rd_fin;

   // 子模块内部信号的显式声明，替代原有的层次引用
   wire [7:0] ff_rdata;
   wire	      ff_empty;
   
   fifo_32B ff(.clk(~clk),
	       .rst(rst),
	       .wdata(data_buffer),
	       .rdata(ff_rdata),
	       .wr_en(ff_we),
	       .rd_en(ff_rd),
	       .empty(ff_empty)
	       );
   assign req_rdata = ff_empty ? 0 : ff_rdata;
   
   //注意： 因为usart规定了上升沿采样，所以我使用和其他组件相反的更新边沿
      
   assign req_done = mem_stat >= mstat_rd_waitdone;
   
   always@(posedge internal_clk)begin      
      if(rst)
	 mem_stat = 0;
      else
	case(mem_stat)
	  mstat_ready:
	    if(req_ready && req_valid && !req_we)
	      mem_stat = mstat_rd_waitdone;
	    	  
	  mstat_rd_waitdone://读取一个字符，但是不消耗
	    if(!req_valid)
	      mem_stat = mstat_rd_consume;
	  
	  mstat_rd_consume:
	    //真正消耗一个字符发生在这里
	    mem_stat = mstat_rd_fin;
	     
	  mstat_rd_fin:
	    mem_stat = mstat_ready;
	  	  
	  default: mem_stat = mstat_ready;
	endcase
   end
   
   //帧开始边沿检测，会丢弃错过的帧,初始化为x是正常情况
   always@(negedge rx)
     if(status == stat_ready)
       rx_req = 1;
     else 
       rx_req = 0;

   //usart侧状态更新逻辑,下降沿，防止时钟竞争
   always@(negedge clk)begin
      if(rst)status = 0;
      case(status)
	stat_ready: 
	  if(rx_req && !req_valid)
	     status = stat_d0; //start rx
	
	stat_rx_fin:
	  if(req_valid == 0)
	     status = stat_ready;
	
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
	  stat_ready: 
	    if(rx_req && !req_valid)
	      data_buffer = 0;
	  
	  default:
	    if(is_rx_stat)
	      data_buffer[status - stat_d0] = rx;
	endcase // case (status)
   end
endmodule
