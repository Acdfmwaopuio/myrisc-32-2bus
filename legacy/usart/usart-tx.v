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

   reg [2:0] mstatus;
   localparam mstat_ready = 0,
	      mstat_work = mstat_ready + 1,
	      mstat_done = mstat_work + 1;
   
   reg [7:0]  data_buffer;
   wire	      clk = clk_sw ? exclk : inclk;
         
   wire is_data_tx = status > stat_start && status < stat_fin;
   wire [2:0] pos = status - stat_d0;

   // 子模块内部信号的显式声明，替代原有的层次引用
   wire [7:0] ff_rdata;
   wire	      ff_full, ff_empty;

   //todo:引入 tx fifo 解决usart/主机 时钟域不同的问题
   wire	      ff_we = mstatus == mstat_work && !ff_full;
   wire	      ff_rd = status == stat_start;
         
   fifo_32B ff(.clk(~clk),
	       .rst(rst),
	       .wdata(req_wdata),
	       .rdata(ff_rdata),
	       .wr_en(ff_we),
	       .rd_en(ff_rd),
	       .full(ff_full),
	       .empty(ff_empty)
	       );
   
   assign req_ready = mstatus == mstat_ready;
   assign req_done = mstatus == mstat_done;
      
   //内存接口状态逻辑
   always@(posedge inclk)
      if(rst)mstatus = 0;
      else
	case(mstatus)
	  mstat_ready:
	    if(req_valid && req_we)
	      mstatus = mstat_work; 
	  mstat_work://这个状态用于写入fifo
	    if(!ff_full)
	      mstatus = mstat_done;
	  mstat_done:
	    if(!req_valid)
	      mstatus = mstat_ready;
	  
	endcase
   
   always@(*) //tx状态机,实际上决定由usart状态逻辑
     case(status)
       stat_ready: tx = 1;
       stat_start: tx = 0;
       stat_fin: tx = 1;
       default:
	 if(is_data_tx)
	   tx = data_buffer[pos];
	 else 
	   tx = 1;
     endcase
   assign clk_out = ~clk;
         
   //usart状态逻辑
   
   always@(posedge clk)begin
      if(rst)status = 0;
      case(status)
	stat_ready: 
	  if(!ff_empty) //直到发完fifo
	       status = stat_start;
	stat_start: status = stat_d0;
	
	//回到预备态，因为使用fifo隔离所以不需要等待握手信号	
	stat_fin: status = stat_ready;
		
	default:
	   if(is_data_tx)
	     status++;
	   else 
	     status = 0;
 
      endcase // case (status)
   end
   //数据逻辑
   always@(negedge clk)begin
      if(rst)data_buffer = 0;
      else 
	case(status) //在开始状态的下降沿采样防止漏采
	  stat_ready: 
	    data_buffer = 0;
	  stat_start: 
	    data_buffer = ff_rdata;
	  default:;
	endcase 
   end // always@ (posedge clk)
  
endmodule
