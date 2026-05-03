module north_bridge #
  (
    parameter 
   data_digits = 32,
   data_bytes = 4
   )
   (
     input			     clk,rst,
   
     input wire [4:0]		     exti,	    //外界中断接口
     output			     intr,
     output [data_digits - 1:0]	     isr_entry,

    //对外接口 cpu为主机 本模块为从机
     input wire			     req_done,	    // 请求传输完成脉冲
     output wire		     req_ready,	    // 总线设备就绪
     output wire [data_digits - 1:0] req_rdata,	    // 读数据
     input wire			     req_we,	    // 写使能，低电平为读取
     input [data_digits - 1:0]	     req_addr,	    // 请求地址
     input wire [data_digits - 1:0]  req_wdata,	    // 写数据
     inout wire			     req_valid,	    // 请求有效
     output wire [data_bytes - 1:0]  req_byte_en,   // 字节使能
   
    //对外接口 南桥为从机 本模块为主机 
     input wire			     sb_req_done,   // 请求传输完成脉冲
				     sb_req_ready, // 总线设备就绪
     input wire [data_digits - 1:0]  sb_req_rdata,  // 读数据
     output wire		     sb_req_we,	    // 写使能，低电平为读取
     output reg [data_digits - 1:0]  sb_req_addr,   // 请求地址
     output wire [data_digits - 1:0] sb_req_wdata,  // 写数据
     output wire		     sb_req_valid,  // 请求有效
     output wire [data_bytes - 1:0]  sb_req_byte_en // 字节使能
    );
   
   //内存选中：地址：低64KB 0x0000_xxxx
   wire			    mem_sel = req_addr[31:16] == 16'b0;

   //选中64K to 128K-1 共64K 地址
   wire			    sel_64K_add_64K = req_addr[31:16] == 16'h1;
   
   //中断控制器选中：地址：64K to 65K-1
   wire			    ic_sel = sel_64K_add_64K && 
                            req_addr[15:10] == 6'b0; //0 to 1K-1

   //usart1选中：65K to 66K-1
   wire			    uc1_sel = sel_64K_add_64K && 
			    req_addr[15:10] == 6'b1; //1K to 2K-1;

   wire [7:0]		    irq_lines = {1'b0, uc1.tx_ready,
					 uc1.rx_req, exti}; //cpu中断接口
   intr_ctrl ic(.clk(clk), //中断控制器
		.rst(rst),
		.intr(intr),
		.req_write(req_we && ic_sel),
		.req_addr({22'h0,req_addr[9:0]}),
		.req_wdata(req_wdata),
		.req_valid(req_valid && ic_sel),
		.irq_lines(irq_lines),
		.isr_entry(isr_entry)
		);
   
   hsbc_ram mem(.clk(clk),
		.rst(rst),
		.req_wdata(req_wdata),
		.req_addr(req_addr),
		.req_valid(req_valid && mem_sel),
		.req_byte_en(req_byte_en),
		.req_write(req_we)
		);

   //片上usart控制器
   usart_ctrl uc1(.clk(clk),
		.rst(rst),
		.req_wdata(req_wdata[7:0]),
		.req_addr(req_addr[7:0]),
		.req_valid(req_valid && uc1_sel),
		.req_we(req_we)
		);
      
   //片选信号分配
   assign req_rdata = //读取
		      ic_sel  ? ic.req_rdata :
                      mem_sel ? mem.req_rdata :
		      uc1_sel ? {24'b0, uc1.req_rdata} :
		      sb_req_rdata;
   
   assign req_done  = //传输完成
		      ic_sel  ? ic.req_done :
		      mem_sel ? mem.req_done :
		      uc1_sel ? uc1.req_done :
		      sb_req_done;
   
   assign req_ready = //传输就绪
		      ic_sel  ? ic.req_ready :
		      mem_sel ? mem.req_ready :
		      uc1_sel ? uc1.req_ready :
		      sb_req_ready;

   
endmodule
