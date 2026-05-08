module hsbc_ram#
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
    
     input wire			     req_write,	  // 写使能，低电平读取
     input wire [data_bytes - 1:0]   req_byte_en, // 请求字节使能
     input wire [data_digits - 1:0]  req_addr,	  // 请求地址
     input wire [data_digits - 1:0]  req_wdata,	  // 写数据
     output reg [data_digits - 1:0]  req_rdata,	  // 读数据
     output reg [1:0]		     status	  // 当前状态			    
    );
   
   parameter st_ready = 0, //状态列举
	     st_done = 1;
   
   //memory body
   reg [data_bits - 1 : 0] data [0 : addr_msb];
      
   assign req_ready = (status == 0);
   assign req_done = (status == st_done);
   
   wire req_read = ~req_write;

   wire [31:0] req_addr_aligned = req_addr & ~(32'b11);

   
   //状态更新逻辑 pedge clk
   always@(posedge clk)
     case(status)
       st_ready: if(req_valid)  status <= st_done;
       st_done:  if(!req_valid) status <= st_ready;
       default:status <= st_ready;
     endcase

   //数据更新逻辑 nedge clk
        `define wr_data(bitpos) \
        if(req_byte_en[(bitpos)]) \
        data[(req_addr) + (bitpos)] <= req_wdata[(((bitpos) + 1) * 8 - 1) : ((bitpos) * 8)]

	`define rd_data(bitpos) data[req_addr + bitpos]
   
   always@(posedge ~clk)
     case(status)	

       st_ready: 
	 if(req_valid)begin
	    
	    if(req_read)req_rdata 
	      = {`rd_data(3), `rd_data(2), `rd_data(1), `rd_data(0)};	   

	    if(req_write) begin
	       `wr_data(0);`wr_data(1);`wr_data(2);`wr_data(3);	
	    end
	 end // if (req_valid)
       
       
       st_done:if(!req_valid)req_rdata = 0;
     endcase // case (status)
   
   task reset;
      integer i;
      begin
	 $display("reset ram data ...");
	 for(i = 0; i <= addr_msb; i = i + 1)data[i] = 0;
	 status <= 0;
	 req_rdata <= 0;
      end
   endtask
   
   always@(posedge clk)
     if(rst)begin	
	reset;

	`ifdef test //read hex from file
	$display("test: ram loading data ...");
	$readmemh("./data/ram_init.hex", data, 0, addr_msb);	
	`endif
     end // if (rst)
   
endmodule // hsb_cache
