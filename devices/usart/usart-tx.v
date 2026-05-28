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
   wire	      we = req_valid && req_we;
         
   wire is_data_tx = status > stat_start && status < stat_fin;
   wire [2:0] pos = status - stat_d0;

   //todo:引入 tx fifo 解决usart/主机 时钟域不同的问题
   wire	      ff_we, ff_rd;
      
   fifo_32B ff(.clk(~clk),
	       .rst(rst),
	       .wdata(req_wdata),
	       .rdata(),
	       .wr_en(ff_we),
	       .rd_en(ff_rd)
	       );
   wire ff_not_empty = !ff.empty;

   assign req_ready = status == stat_ready;
   assign req_done = status == stat_done;


   reg [2:0] mstatus;
   localparam mstat_ready = 0,
	      mstat_work = mstat_ready + 1,
	      mstat_done = mstat_work + 1;
      
   //内存接口状态逻辑
   always@(posedge inclk)begin
      if(rst)status = 0;
      else
	case(mstatus)
	  mstat_ready:
	    if(req_valid);
	  mstat_work:;
	  
	endcase
   end
   
   always@(*) //tx状态机,实际上决定由状态逻辑
     case(status)
       stat_ready: tx = 1;
       stat_start: tx = 0;
       stat_fin: tx = 1;
       default:
	 if(is_data_tx)tx = data_buffer[pos];
	 else tx = 1;
     endcase
   assign clk_out = ~clk;
         
   //usart状态逻辑
   always@(posedge clk)begin
      if(rst)status = 0;
      case(status)
	stat_ready: 
	  if(we)
	    status = stat_start;
	
	stat_start: status = stat_d0;
	
	stat_fin: status = stat_done;
	
	stat_done: 
	  if(!req_valid)
	    status = stat_ready;
	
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
	  stat_start: 
	    if(we)data_buffer = req_wdata;
	  stat_ready, stat_done: data_buffer = 0;
	  default:;
	endcase 
   end // always@ (posedge clk)
  
endmodule
