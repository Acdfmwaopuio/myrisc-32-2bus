module myrisc32_soc#
  (
    parameter 
   data_digits = 32,
   data_bytes = 4,
   // 调试链路的位周期 = dbg_reload+1 个 clk。
   // 默认 116 是给 13.5MHz（27MHz 二分频）下 115200 波特用的；
   // 仿真里传一个很小的值跑得快（见 tbs/dbg-tb.v）。
   parameter [15:0] dbg_reload = 16'd116
   )
   (
    input	clk,rst,
    output	usart1_tx, usart1_clkout,
    input	usart1_rx, usart1_clkin,
    input [4:0]	exti,
    inout	gpio, //简单 GPIO: CPU 写 0x0001_0800 的 bit0
    //调试链路（板载 USB-UART：pin 70 -> dbg_rx, pin 69 <- dbg_tx）。
    //不定义 DBG 时整块调试逻辑被裁掉，dbg_tx 恒为 1（串口空闲高）、dbg_rx 不用；
    //所以现有的 tb / pico_top 不改一行也不受影响。
    input	dbg_rx,
    output	dbg_tx
    );

   wire        nb_req_done, nb_req_ready, nb_req_valid, nb_req_we;
   wire [31:0] nb_req_addr, nb_req_rdata, nb_req_wdata;
   wire [3:0]  nb_req_byte_en;
   // CPU 的总线请求先落到 cpu_req_*，再由 dbg_stop 决定谁去驱动北桥
   wire        cpu_req_valid, cpu_req_we;
   wire [31:0] cpu_req_addr, cpu_req_wdata;
   wire [3:0]  cpu_req_byte_en;
   wire [7:0]  nb_irq_lines;
   wire        nb_intr;
   wire [31:0] nb_isr_entry;
   // （原来这里还有一根 nb_uc1_rdata，声明了但从来没接，顺手删掉）

   //北桥 <-> 从机：公共通路 + 每个从机自己的 valid/ready/done/rdata
   //（片选在北桥内部生成，不出端口，所以这里没有 *_sel）
   wire [31:0] s_addr, s_wdata;
   wire [3:0]  s_byte_en;
   wire        s_we;
   wire        mem_valid,  mem_ready,  mem_done;
   wire [31:0] mem_rdata;
   wire        ic_valid,   ic_ready,   ic_done;
   wire [31:0] ic_rdata;
   wire        uc1_valid,  uc1_ready,  uc1_done;
   wire [31:0] uc1_rdata;
   wire        gpio_valid, gpio_ready, gpio_done;
   wire [31:0] gpio_rdata;
      
   // ---- 调试模块（DM）：第二总线主机 + CPU 时钟门控 ----
`ifdef DBG
   wire        dbg_req_valid, dbg_req_we;
   wire [31:0] dbg_req_addr, dbg_req_wdata;
   wire [3:0]  dbg_req_byte_en;
   wire        dbg_stop, dbg_cpu_rst;

   dbg #(.RELOAD(dbg_reload)) dm(
	     .clk(clk), .rst(rst),
	     .uart_rx(dbg_rx), .uart_tx(dbg_tx),
	     //执行控制
	     .debug_stop(dbg_stop), .cpu_rst(dbg_cpu_rst),
	     //总线主机口
	     .req_valid(dbg_req_valid), .req_we(dbg_req_we),
	     .req_addr(dbg_req_addr), .req_wdata(dbg_req_wdata),
	     .req_byte_en(dbg_req_byte_en),
	     .req_ready(nb_req_ready), .req_done(nb_req_done),
	     .req_rdata(nb_req_rdata)
	     );
`else
   // 不定义 DBG：调试模块整块裁掉，综合结果与加调试之前一致。
   // dbg_req_* 仍然声明成常量 0 —— 下面那个 mux 因此在两种配置下都能编过，
   // 且 dbg_stop 是常量 0，综合时会直接被折叠掉，不产生任何逻辑。
   wire        dbg_stop    = 1'b0;
   wire        dbg_cpu_rst = 1'b0;
   wire        dbg_req_valid = 1'b0, dbg_req_we = 1'b0;
   wire [31:0] dbg_req_addr = 32'h0, dbg_req_wdata = 32'h0;
   wire [3:0]  dbg_req_byte_en = 4'h0;
   assign      dbg_tx      = 1'b1;	//串口空闲高
`endif

   // ---- 主机口 mux ----
   // 只有 CPU 时钟被钳住时 DM 才独占总线，互斥由 dbg_stop 保证，所以这里是纯 mux：
   // 不需要仲裁器，也就没有"两个主机抢同一笔事务"的死锁面。
   // 应答侧（nb_req_ready/done/rdata）是北桥的输出、两边都接，不用 mux：
   // CPU 被钳住时它不采样；DM 事务期间 CPU 的 req_valid 也被这里切掉了。
   assign nb_req_valid   = dbg_stop ? dbg_req_valid   : cpu_req_valid;
   assign nb_req_we      = dbg_stop ? dbg_req_we      : cpu_req_we;
   assign nb_req_addr    = dbg_stop ? dbg_req_addr    : cpu_req_addr;
   assign nb_req_wdata   = dbg_stop ? dbg_req_wdata   : cpu_req_wdata;
   assign nb_req_byte_en = dbg_stop ? dbg_req_byte_en : cpu_req_byte_en;

   // ---- CPU 用被 dbg_stop 门控的时钟，其余所有模块留在自由时钟上 ----
   //   * 门控只加在 cpu 上：DM / 北桥 / 内存（宽 RAM + 适配器）必须一直跑，
   //     否则时钟一停 DM 自己也动不了、RAM 也写不进去。
   //   * dbg_stop 是 clk 上升沿打出来的寄存器，它变化时 clk 已经是 1，
   //     所以这个或门不产生毛刺，也不会让 CPU 多挨一个"早沿"；
   //     CPU 内部正负沿都在用（mcode_ctrl_v2 的 mpc 在 negedge、regf 用 ~clk），
   //     恢复时第一个沿正好是配对的下降沿，交替顺序不变，状态不丢也不重复。
   wire cpu_clk = clk | dbg_stop;

   cpu cu(
	  .clk(cpu_clk),
	  .rst(rst | dbg_cpu_rst),
	  //内存接口
	  .req_done(nb_req_done),
	  .req_ready(nb_req_ready),
	  .req_valid(cpu_req_valid),
	  .req_we(cpu_req_we),
	  .req_addr(cpu_req_addr),
	  .req_rdata_in(nb_req_rdata),
	  .req_wdata(cpu_req_wdata),
	  .req_byte_en(cpu_req_byte_en),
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

   // ---- 从机 0：内存（实例名保持 mem，tb 的 soc.mem.* 引用不变）----
   //   宽 RAM + 窗口适配器（原 hsb_ram 字节串行实现已移入 legacy/）。
   //   AW=14 -> 16384 字 = 64KB，与原来同容量，所以 BSRAM 占用不变
   //   （32 块 18Kb），只是每次访问从 ~7 拍降到 2 拍。
   //   改 AW=11 即 8KB，BSRAM 从 32 块降到 4 块。
   //   tb 分层访问 RAM 内容的新路径：soc.mem.ram.mem[字地址]
   ram_win_adapter #(.AW(14)) mem(.clk(clk),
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
