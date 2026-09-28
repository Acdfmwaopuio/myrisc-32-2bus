module myrisc32_soc#
  (
    parameter 
   data_digits = 32,
   data_bytes = 4
   )
   (
    input	clk,rst,
    output	usart1_tx, usart1_clkout,
    input	usart1_rx, usart1_clkin,
    input [4:0]	exti,
    output	gpio		//简单 GPIO: CPU 写 0x0001_0800 的 bit0
    );

   wire        nb_req_done, nb_req_ready, nb_req_valid, nb_req_we;
   wire [31:0] nb_req_addr, nb_req_rdata, nb_req_wdata;
   wire [3:0]  nb_req_byte_en;
   wire [7:0]  nb_irq_lines;
   wire        nb_intr;
   wire [31:0] nb_isr_entry;
   // （原来这里还有一根 nb_uc1_rdata，声明了但从来没接，顺手删掉）

   //北桥 <-> 从机：公共通路 + 每个从机自己的 valid/sel/ready/done/rdata
   wire [31:0] s_addr, s_wdata;
   wire [3:0]  s_byte_en;
   wire        s_we;
   wire        mem_valid,  mem_sel,  mem_ready,  mem_done;
   wire [31:0] mem_rdata;
   wire        ic_valid,   ic_sel,   ic_ready,   ic_done;
   wire [31:0] ic_rdata;
   wire        uc1_valid,  uc1_sel,  uc1_ready,  uc1_done;
   wire [31:0] uc1_rdata;
   wire        gpio_valid, gpio_sel, gpio_ready, gpio_done;
   wire [31:0] gpio_rdata;
      
   cpu cu(
	  .clk(clk),
	  .rst(rst),
	  //内存接口
	  .req_done(nb_req_done),
	  .req_ready(nb_req_ready),
	  .req_valid(nb_req_valid),
	  .req_we(nb_req_we),
	  .req_addr(nb_req_addr),
	  .req_rdata_in(nb_req_rdata),
	  .req_wdata(nb_req_wdata),
	  .req_byte_en(nb_req_byte_en),
	  //中断接口
	  .intr(nb_intr),
	  .irq_lines(nb_irq_lines),
	  .isr_entry(nb_isr_entry)
	  );
   
   //北桥：只做译码/片选/回读，设备全在本文件里
   north_bridge_v2 nb(
		   .clk(clk),
		   .rst(rst),
		   .req_done(nb_req_done),
		   .req_ready(nb_req_ready),
		   .req_valid(nb_req_valid),
		   .req_rdata(nb_req_rdata),
		   .req_wdata(nb_req_wdata),
		   .req_addr(nb_req_addr),
		   .req_we(nb_req_we),
		   .req_byte_en(nb_req_byte_en),

		   .s_addr(s_addr), .s_wdata(s_wdata),
		   .s_byte_en(s_byte_en), .s_we(s_we),

		   .mem_valid(mem_valid), .mem_ready(mem_ready), 
		   .mem_done(mem_done), .mem_rdata(mem_rdata),

		   .ic_valid(ic_valid), .ic_ready(ic_ready),   
		   .ic_done(ic_done),   .ic_rdata(ic_rdata),

		   .uc1_valid(uc1_valid), .uc1_ready(uc1_ready), 
		   .uc1_done(uc1_done), .uc1_rdata(uc1_rdata),

		   .gpio_valid(gpio_valid), .gpio_ready(gpio_ready), 
		   .gpio_done(gpio_done), .gpio_rdata(gpio_rdata)
		   );

   // ---- 从机 0：内存（实例名保持 mem，tb 的 soc.nb.mem.* 只需去掉 nb）----
   hsb_ram mem(.clk(clk),
		.rst(rst),
		.req_wdata(s_wdata),
		.req_addr(s_addr),
		.req_valid(mem_valid),
		.req_byte_en(s_byte_en),
		.req_we(s_we),
		.req_rdata(mem_rdata),
		.req_done(mem_done),
		.req_ready(mem_ready)
		);

   // ---- 从机 1：中断控制器 ----
   // 原来 req_write 接的是 `req_we && ic_sel`，而模块内部只在 if(req_valid) 里用它
   // （intr_ctrl.v:107-108），所以换成 `s_we && ic_valid` 行为等价、语义更严。
   intr_ctrl ic(.clk(clk),
		.rst(rst),
		.intr(nb_intr),
		.req_write(s_we && ic_valid),
		.req_addr({22'h0, s_addr[9:0]}),
		.req_wdata(s_wdata),
		.req_valid(ic_valid),
		.irq_lines(nb_irq_lines),
		.isr_entry(nb_isr_entry),
		.req_rdata(ic_rdata),
		.req_done(ic_done),
		.req_ready(ic_ready)
		);

   // ---- 从机 2：片上 usart1 ----
   // 默认不定义 USE_USART 时整个片上 usart 被裁掉（常量顶替 + 引脚安全电平）。
   // 原来这两半分别在 north_bridge 的两处 ifdef 里，现在合并到一处，裁剪范围一眼看得全。
`ifdef USE_USART
   wire [7:0]  uc1_req_rdata;
   wire        uc1_req_ready, uc1_req_done, uc1_rx_req, uc1_tx_ready;
   usart_ctrl uc1(.clk(clk),
		  .rst(rst),
		  .req_wdata(s_wdata[7:0]),
		  .req_addr(s_addr[7:0]),
		  .req_valid(uc1_valid),
		  .req_we(s_we),
		  .req_rdata(uc1_req_rdata),
		  .req_done(uc1_req_done),
		  .req_ready(uc1_req_ready),
		  .rx_req(uc1_rx_req),
		  .tx_ready(uc1_tx_ready),
		  .tx(usart1_tx), .rx(usart1_rx), 
		  .clk_in(usart1_clkin), .clk_out(usart1_clkout)
		  );
`else
   //条件禁用片上 usart：用常量顶替，便于综合整体裁掉
   wire [7:0]  uc1_req_rdata  = 8'h00;
   wire        uc1_req_ready  = 1'b1,
	       uc1_req_done   = 1'b1,
	       uc1_rx_req     = 1'b0,
	       uc1_tx_ready   = 1'b0;
   //usart 被裁掉时把串口引脚置为安全电平（tx 空闲高、clk_out 低）
   assign usart1_tx      = 1'b1;
   assign usart1_clkout  = 1'b0;
`endif

   //usart 是 8 位设备，桥侧统一按 32 位回读，这里零扩展（原来在桥里做）
   assign uc1_rdata = {24'b0, uc1_req_rdata};
   assign uc1_done  = uc1_req_done;
   assign uc1_ready = uc1_req_ready;

   // ---- 从机 3：简单 GPIO ----
   // 先原样搬过来（ready/done 恒 1，写 odr 的 bit0），行为零变化。
   // 单周期从机。
   gpio_reg gpio_dev(.clk(clk),
		     .rst(rst),
		     .req_valid(gpio_valid),
		     .req_we(s_we),
		     .req_wdata(s_wdata),
		     .req_rdata(gpio_rdata),
		     .req_ready(gpio_ready),
		     .req_done(gpio_done),
		     .gpio(gpio)
		     );
   // ---- 中断聚合（原来在 north_bridge 里）----
   assign nb_irq_lines = {1'b0, uc1_tx_ready,
			  uc1_rx_req, exti}; //cpu中断接口
   
endmodule
