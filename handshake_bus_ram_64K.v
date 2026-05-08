module virt_sram#
  (
    parameter 
   addr_bits = 16,
   capacity = 1 << addr_bits,
   addr_msb = capacity - 1
   )
   (
    input		  clk, we, rst,
    input [addr_bits-1:0] addr,
    input [7:0]		  din,
    output [7:0]	  dout
    );
      
   reg [7:0] data [addr_msb:0];
   
   assign dout = data[addr];
   integer i;   
   always@(posedge clk)
     if(rst)begin 
	for(i = 0; i < capacity; i=i+1)
	 data[i] = 0;
	$readmemh("./data/ram_init.hex", data, 0, addr_msb);
     end       
     else if(we) data[addr] = din;
   
endmodule
   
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
     input wire			     clk,rst,

    //handshake bus
     input wire			     req_valid,	  // 请求有效
     output wire		     req_ready,	  // 内存准备好接收新请求
     output wire		     req_done,	  // 传输完成脉冲
    
     input wire			     req_we,	  // 写使能，低电平读取
     input wire [data_bytes - 1:0]   req_byte_en, // 请求字节使能
     input wire [data_digits - 1:0]  req_addr,	  // 请求地址
     input wire [data_digits - 1:0]  req_wdata,	  // 写数据
     output reg [data_digits - 1:0]  req_rdata,	  // 读数据
     output reg [2:0]		     status	  // 当前状态			    
    );
   
   parameter st_ready = 0, //状态列举
	     st_d0 = st_ready + 1,
	     st_done = st_d0 + 4;
         
   assign req_ready = (status == 0);
   assign req_done = (status == st_done);
   
   wire [31:0] req_addr_aligned = req_addr & ~(32'b11);

   wire is_acc_data = status > st_ready && status < st_done;
   wire [1:0] pos = status - st_ready;
         
   //状态更新逻辑 pedge clk
   always@(posedge clk)
     case(status)
       st_ready: if(req_valid)  status <= st_d0;
       st_done:  if(!req_valid) status <= st_ready;
       default:
	 if(is_acc_data)status++;
	 else status <= st_ready;
     endcase // case (status)

   reg [7:0] wdata;
   
   always@(*)begin
     case(pos)
       0: wdata = req_wdata[7:0];
       1: wdata = req_wdata[15:8];
       2: wdata = req_wdata[23:16];
       3: wdata = req_wdata[31:24];
     endcase
   end

   wire [7:0] rdata;
   
   //数据更新逻辑
   always@(negedge clk)
     case(status)
       st_ready: req_rdata = 0;
       st_done:  if(!req_valid) req_rdata = 0;
       default:
	 if(is_acc_data && req_byte_en[pos])
	   if(~req_we)
	     case(pos)
	       0:req_rdata[7:0]   = rdata;
	       1:req_rdata[15:8]  = rdata;
	       2:req_rdata[23:16] = rdata;
	       3:req_rdata[31:24] = rdata;
	     endcase // case (pos)
     endcase // case (status)

   wire [15:0] maddr = req_addr + pos;
   
   virt_sram sram(
		 .clk(~clk),
		 .addr(maddr),
		 .dout(rdata),
		 .din(wdata),
		 .rst(rst),
		 .we(is_acc_data && req_we)
		 );
   
endmodule // hsb_cache
