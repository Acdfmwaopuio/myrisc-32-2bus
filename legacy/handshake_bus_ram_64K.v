module hsb_ram# //面向真实访问速度的RAM
  (
   //默认64K*8it,32bit接口
    parameter 
   addr_bits = 16,
   capacity = 1 << addr_bits,
   addr_msb = capacity - 1,
   data_bits = 8,
   data_digits = 32,
   data_bytes = 4  
   )
   (
     input wire			    clk,rst,

    //handshake bus
     input wire			    req_valid,	 // 请求有效
     output wire		    req_ready,	 // 内存准备好接收新请求
     output wire		    req_done,	 // 传输完成脉冲
   
     input wire			    req_we,	 // 写使能，低电平读取
     input wire [data_bytes - 1:0]  req_byte_en, // 请求字节使能
     input wire [data_digits - 1:0] req_addr,  // 请求地址
     input wire [data_digits - 1:0] req_wdata, // 写数据
     output reg [data_digits - 1:0] req_rdata, // 读数据
     output reg [3:0] status // 当前状态			    
    );
   
   parameter st_ready = 0, //状态列举
	     st_wr_d0 = st_ready + 1,
	     st_wr_done = st_wr_d0 + 4,
	     st_rd_start = st_wr_done + 1,
	     st_rd_d0 = st_rd_start + 1,
	     st_rd_done = st_rd_d0 + 4,
	     st_done = st_rd_done + 1;
   
   assign req_ready = status == st_ready;
   assign req_done = status == st_done;
   
   wire [31:0] req_addr_aligned = req_addr & ~(32'b11);

   wire	       tmp1 = status > st_ready;
   
   wire	       is_acc_data = (status >= st_wr_d0 && status < st_wr_done) ||
	       (status > st_rd_start && status < st_rd_done);
   
   
   //状态更新逻辑 
   always@(negedge clk)
     case(status)
       
       st_ready: 
	 if(req_valid)
	   if(req_we)status = st_wr_d0;
	   else status = st_rd_start;
       st_rd_start: status = st_rd_d0;
       st_wr_done, st_rd_done: status = st_done;
       st_done:  if(!req_valid) status = st_ready;
       default:
	 if(is_acc_data)status++;
	 else status = st_ready;
     endcase // case (status)

   reg [7:0] wdata;
   
   always@(*)begin
      case(status)
	st_wr_d0 + 0: wdata = req_wdata[7:0];
	st_wr_d0 + 1: wdata = req_wdata[15:8];
	st_wr_d0 + 2: wdata = req_wdata[23:16];
	st_wr_d0 + 3: wdata = req_wdata[31:24];
	default: wdata = 0;
      endcase
   end

   wire [7:0] rdata;
   
   //数据更新逻辑
   always@(posedge clk)
     case(status)
       st_ready: req_rdata = 0;
       st_rd_done: if(!req_valid) req_rdata = 0;
       default:
	 case(status)
	   st_rd_d0 + 0: req_rdata[7:0]   = rdata;
	   st_rd_d0 + 1: req_rdata[15:8]  = rdata;
	   st_rd_d0 + 2: req_rdata[23:16] = rdata;
	   st_rd_d0 + 3: req_rdata[31:24] = rdata;
	 endcase 
     endcase // case (status)

   reg [15:0] maddr;
   always@(*)     
     case(status)
       st_rd_start,  st_wr_d0 + 0 : maddr = req_addr + 0;
       st_rd_d0 + 0, st_wr_d0 + 1 : maddr = req_addr + 1;
       st_rd_d0 + 1, st_wr_d0 + 2 : maddr = req_addr + 2;
       st_rd_d0 + 2, st_wr_d0 + 3 : maddr = req_addr + 3;
       st_rd_d0 + 3: maddr = 0;
       default: maddr = 0;
     endcase 

   reg we;
   always@(*)
     if(is_acc_data && req_we)
       case(status)
	 st_wr_d0 + 0 : we = req_byte_en[0];
	 st_wr_d0 + 1 : we = req_byte_en[1];
	 st_wr_d0 + 2 : we = req_byte_en[2];
	 st_wr_d0 + 3 : we = req_byte_en[3];
	 default: we = 0;	 
       endcase
     else we = 0;
   
   virt_sram sram(
		  .clk(clk),
		  .addr(maddr),
		  .dout(rdata),
		  .din(wdata),
		  .rst(rst),
		  .we(we),
		  .sel(req_valid)
		  );
   
endmodule // hsb_cache
