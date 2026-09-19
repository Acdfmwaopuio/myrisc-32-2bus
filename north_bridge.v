module north_bridge #
  (
    parameter 
   data_digits = 32,
   data_bytes = 4
   )
   (
     input			     clk,rst,
   
     input wire [4:0]		     exti,	     //外界中断接口
     output			     intr,
     output [data_digits - 1:0]	     isr_entry,

    //对外接口 cpu为主机 本模块为从机
     output reg			     req_done,	     // 请求传输完成脉冲
     output reg			     req_ready,	     // 总线设备就绪
     output reg [data_digits - 1:0]  req_rdata,	     // 读数据
     input wire			     req_we,	     // 写使能，低电平为读取
     input [data_digits - 1:0]	     req_addr,	     // 请求地址
     input wire [data_digits - 1:0]  req_wdata,	     // 写数据
     input wire			     req_valid,	     // 请求有效
     input wire [data_bytes - 1:0]   req_byte_en,    // 字节使能
   
    //对外接口 南桥为从机 本模块为主机 
     input wire			     sb_req_done,    // 请求传输完成脉冲
				     sb_req_ready, // 总线设备就绪
     input wire [data_digits - 1:0]  sb_req_rdata,   // 读数据
     output wire		     sb_req_we,	     // 写使能，低电平为读取
     output reg [data_digits - 1:0]  sb_req_addr,    // 请求地址
     output wire [data_digits - 1:0] sb_req_wdata,   // 写数据
     output wire		     sb_req_valid,   // 请求有效
     output wire [data_bytes - 1:0]  sb_req_byte_en, // 字节使能
    
     input			     uc1_rx, uc1_clk_in,
     output			     uc1_tx, uc1_clk_out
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

   // 子模块内部信号的显式声明，替代原有的层次引用
   wire [7:0]  uc1_req_rdata;
   wire        uc1_req_ready, uc1_req_done, uc1_rx_req, uc1_tx_ready;
   wire [31:0] ic_req_rdata, mem_req_rdata;
   wire        ic_req_ready, ic_req_done, mem_req_ready, mem_req_done;

   wire [7:0]		    irq_lines = {1'b0, uc1_tx_ready,
					 uc1_rx_req, exti}; //cpu中断接口
   intr_ctrl ic(.clk(clk), //中断控制器
		.rst(rst),
		.intr(intr),
		.req_write(req_we && ic_sel),
		.req_addr({22'h0,req_addr[9:0]}),
		.req_wdata(req_wdata),
		.req_valid(req_valid && ic_sel),
		.irq_lines(irq_lines),
		.isr_entry(isr_entry),
		.req_rdata(ic_req_rdata),
		.req_done(ic_req_done),
		.req_ready(ic_req_ready)
		);
   
   hsb_ram mem(.clk(clk),
		.rst(rst),
		.req_wdata(req_wdata),
		.req_addr(req_addr),
		.req_valid(req_valid && mem_sel),
		.req_byte_en(req_byte_en),
		.req_we(req_we),
		.req_rdata(mem_req_rdata),
		.req_done(mem_req_done),
		.req_ready(mem_req_ready)
		);

   //片上usart控制器
   usart_ctrl uc1(.clk(clk),
		  .rst(rst),
		  .req_wdata(req_wdata[7:0]),
		  .req_addr(req_addr[7:0]),
		  .req_valid(req_valid && uc1_sel),
		  .req_we(req_we),
		  .req_rdata(uc1_req_rdata),
		  .req_done(uc1_req_done),
		  .req_ready(uc1_req_ready),
		  .rx_req(uc1_rx_req),
		  .tx_ready(uc1_tx_ready),
		  .tx(uc1_tx), .rx(uc1_rx), 
		  .clk_in(uc1_clk_in), .clk_out(uc1_clk_out)
		  );
      
   //片选信号分配：三个 sel 互斥，使用并行 mux($pmux) 而非优先级链
   task nb_sel_assign;
      input [data_digits - 1:0] rd;
      input			dn, ry;
      begin
	 req_rdata = rd;
	 req_done  = dn;
	 req_ready = ry;
      end
   endtask

   wire [2:0] __sel = {ic_sel, mem_sel, uc1_sel};
   
   always@(*)     
     case (__sel)
       3'b100:  nb_sel_assign(ic_req_rdata,  ic_req_done,  ic_req_ready); //中断控制器
       3'b010:  nb_sel_assign(mem_req_rdata, mem_req_done, mem_req_ready); //内存
       3'b001:  nb_sel_assign({24'b0, uc1_req_rdata}, uc1_req_done, uc1_req_ready); //片上usart1
       //default: nb_sel_assign(sb_req_rdata,  sb_req_done,  sb_req_ready); //南桥
       default: nb_sel_assign(0,0,0);//先省略它们
     endcase
     
endmodule
