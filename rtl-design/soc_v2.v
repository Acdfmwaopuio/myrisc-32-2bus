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
    output	uart1_tx,
    input	uart1_rx,
    input [4:0]	exti,
    inout [7:0]	gpio, //8 位准双向 GPIO（设备 7）：+0x00 ODR（写 0 强拉低 / 写 1 释放）
                          //                    +0x04 IDR（引脚真实电平）
                          //基址 0xFFFF_F800（偏移 -0x800），弱上拉在板级 .cst 里
    //GPIO 的 ODR 镜像（组合输出，**不是**引脚电平）：板级拿它去驱动 LED 之类，
    // 不必走"读引脚"那条会被准双向高阻态搅乱的路。不用就地悬空。
    output [7:0] gpio_odr,
    //调试链路（板载 USB-UART：pin 70 -> dbg_rx, pin 69 <- dbg_tx）。
    //不定义 DBG 时整块调试逻辑被裁掉，dbg_tx 恒为 1（串口空闲高）、dbg_rx 不用；
    //所以现有的 tb / pico_top 不改一行也不受影响。
    input	dbg_rx,
    output	dbg_tx
    );

   // ---- 主机口 0：CPU / DM（北桥的两个主机口之一）----
   wire        h0_req_valid, h0_req_we;
   wire [31:0] h0_req_addr, h0_req_wdata;
   wire [3:0]  h0_req_byte_en;
   wire        h0_req_ready, h0_req_done;
   wire [31:0] h0_req_rdata;

   // CPU 的总线请求先落到 cpu_req_*，再由 dbg_stop 决定谁去驱动主机口 0
   wire        cpu_req_valid, cpu_req_we;
   wire [31:0] cpu_req_addr, cpu_req_wdata;
   wire [3:0]  cpu_req_byte_en;

   // ---- 主机口 1：DMA（北桥的另一个主机口）----
   wire        h1_req_valid, h1_req_we;
   wire [31:0] h1_req_addr, h1_req_wdata;
   wire [3:0]  h1_req_byte_en;
   wire        h1_req_ready, h1_req_done;
   wire [31:0] h1_req_rdata;

   // ---- 所有权 / 违规（see doc/dma-design.md §4.2 / §5.2）----
   wire [15:0] own;                              // 位号 = 设备号
   wire        perr_set, perr_is_dma, perr_is_cpu;
   wire [3:0]  perr_dev;

   // 主机口 0 的事务结果：未分配 / 被 DMA 占用。北桥给，DM 用。
   wire        h0_nodev, h0_viol;

   wire [7:0]  nb_irq_lines;
   wire        nb_intr;
   wire [31:0] nb_isr_entry;

   // ---- 北桥 <-> 10 个设备端口 ----
   // 每个设备一套**完整**通路：valid/we/addr/wdata/byte_en + ready/done/rdata。
   // 不再有"一根公共 s_addr 广播"：两个主机可能同拍访问**不同**设备，各有各的
   // 地址，所以地址必须每设备一份。（这是相对单主机版本最大的结构差异。）
   //   位号：0 block0 / 1-4 data1-4 / 5 intr_ctrl / 6 usart1 / 7 gpio
   //         8 dma_ctrl / 9 bus_ctrl_reg
   wire        b0_valid,   b0_we,   b0_ready,   b0_done;
   wire [31:0] b0_addr,    b0_wdata, b0_rdata;
   wire [3:0]  b0_byte_en;

   wire        d1_valid,   d1_we,   d1_ready,   d1_done;
   wire [31:0] d1_addr,    d1_wdata, d1_rdata;
   wire [3:0]  d1_byte_en;

   wire        d2_valid,   d2_we,   d2_ready,   d2_done;
   wire [31:0] d2_addr,    d2_wdata, d2_rdata;
   wire [3:0]  d2_byte_en;

   wire        d3_valid,   d3_we,   d3_ready,   d3_done;
   wire [31:0] d3_addr,    d3_wdata, d3_rdata;
   wire [3:0]  d3_byte_en;

   wire        d4_valid,   d4_we,   d4_ready,   d4_done;
   wire [31:0] d4_addr,    d4_wdata, d4_rdata;
   wire [3:0]  d4_byte_en;

   wire        ic_valid,   ic_we,   ic_ready,   ic_done;
   wire [31:0] ic_addr,    ic_wdata, ic_rdata;
   wire [3:0]  ic_byte_en;

   wire        uc1_valid,  uc1_we,  uc1_ready,  uc1_done;
   wire [31:0] uc1_addr,   uc1_wdata, uc1_rdata;
   wire [3:0]  uc1_byte_en;

   wire        gpio_valid, gpio_we, gpio_ready, gpio_done;
   wire [31:0] gpio_addr,  gpio_wdata, gpio_rdata;
   wire [3:0]  gpio_byte_en;

   wire        dma_valid,  dma_we,  dma_ready,  dma_done;
   wire [31:0] dma_addr,   dma_wdata, dma_rdata;
   wire [3:0]  dma_byte_en;

   wire        bc_valid,   bc_we,   bc_ready,   bc_done;
   wire [31:0] bc_addr,    bc_wdata, bc_rdata;
   wire [3:0]  bc_byte_en;

   // DMA 的状态/中断（irq 走 nb_irq_lines[7]，见文件末尾）
   // dma_busy 目前**只连不读**：留作将来"冻结 DMA"（§7.6 的 Q6）和调试观察用。
   // 综合会把它优化掉，所以现在不占资源；但名字留着，免得下次要加时找不到钩子。
   wire        dma_irq, dma_busy;
      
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
	     .req_ready(h0_req_ready), .req_done(h0_req_done),
	     .req_rdata(h0_req_rdata),
	     // 本笔事务成不成：由北桥当场判，DM 不再自己拿地址上界去猜
	     .req_nodev(h0_nodev), .req_viol(h0_viol)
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

   // ---- 主机口 0 的 mux（CPU / DM）----
   // 只有 CPU 时钟被钳住时 DM 才独占总线，互斥由 dbg_stop 保证，所以这里是纯 mux：
   // 不需要仲裁器，也就没有"两个主机抢同一笔事务"的死锁面。
   // 注意：这只是**主机口 0 内部**的 mux（CPU 与 DM 二者选一）。
   // 北桥那边还有第二个主机口（DMA），两个口之间的互斥靠 own（排他所有权），
   // 同样不需要仲裁器 —— 见 north_bridge_v2.v 头部。
   // 应答侧（h0_req_ready/done/rdata）是北桥的输出、两边都接，不用 mux：
   // CPU 被钳住时它不采样；DM 事务期间 CPU 的 req_valid 也被这里切掉了。
   assign h0_req_valid   = dbg_stop ? dbg_req_valid   : cpu_req_valid;
   assign h0_req_we      = dbg_stop ? dbg_req_we      : cpu_req_we;
   assign h0_req_addr    = dbg_stop ? dbg_req_addr    : cpu_req_addr;
   assign h0_req_wdata   = dbg_stop ? dbg_req_wdata   : cpu_req_wdata;
   assign h0_req_byte_en = dbg_stop ? dbg_req_byte_en : cpu_req_byte_en;

   // ---- CPU 用被 dbg_stop 门控的时钟，其余所有模块留在自由时钟上 ----
   //   * 门控只加在 cpu 上：DM / 北桥 / 内存（宽 RAM + 适配器）必须一直跑，
   //     否则时钟一停 DM 自己也动不了、RAM 也写不进去。
   //   * dbg_stop 是 clk 上升沿打出来的寄存器，它变化时 clk 已经是 1，
   //     所以这个或门不产生毛刺，也不会让 CPU 多挨一个"早沿"；
   //     CPU 内部正负沿都在用（mcode_ctrl_v2 的 mpc 在 negedge、regf 用 ~clk），
   //     恢复时第一个沿正好是配对的下降沿，交替顺序不变，状态不丢也不重复。
   //
   // ⚠ 但 `clk | dbg_stop` 是**一个或门的输出**，在布线器眼里就是个普通信号：
   //   它会按普通走线布，同一个时钟到不同列的到达时间能差到 ~2ns，直接打穿 hold。
   //   实测（27MHz 直连、加 DM）：`clk-skew -1.96ns`，把 `soc.cu.dtmp_we` →
   //   `soc.cu.data_temp[1].CE` 那条路径打成 -0.32ns。
   //   同一个坑在 pico_dbg_top.v 的分频器那条路上已经踩过一次（那里 skew -0.85ns）。
   //   修法：把**门控结果推上全局时钟网** —— "先门控、后全局缓冲"是标准做法，
   //   Gowin 的 BUFG 就是干这个的。偏斜降到全局网的量级之后 hold 就不再由它决定。
   //
   // 为什么包在 `ifdef BUFG_CLK` 里
   // ------------------------------
   //   BUFG 是厂商原语，仿真要靠 sim_cells.v 的替身（纯连线 `assign O = I`）。
   //   板级 Makefile（tops/dbg）会**同时**加 `-D BUFG_CLK` 并把 sim_cells.v 放进
   //   源文件清单，两边都成立；而其余测试台不带这个宏，走下面那条纯连线分支。
   //   这不影响仿真有效性：替身本来就是纯连线，**两条路在仿真里语义完全相同**，
   //   而"跨列偏斜"恰恰是仿真看不见的纯物理现象。
   //   另外注意门控**只在 -D DBG 时真正存在**：没有 DBG 时 dbg_stop 是常量 0，
   //   `clk | 1'b0` 会被综合折掉，所以 tops/blinky 那条路没有这个网、不需要 BUFG。
`ifdef BUFG_CLK
   wire cpu_clk_gated = clk | dbg_stop;
   wire cpu_clk;
   BUFG bufg_cpu (.I(cpu_clk_gated), .O(cpu_clk));
`else
   wire cpu_clk = clk | dbg_stop;
`endif

   cpu cu(
	  .clk(cpu_clk),
	  .rst(rst | dbg_cpu_rst),
	  //内存接口
	  .req_done(h0_req_done),
	  .req_ready(h0_req_ready),
	  .req_valid(cpu_req_valid),
	  .req_we(cpu_req_we),
	  .req_addr(cpu_req_addr),
	  .req_rdata_in(h0_req_rdata),
	  .req_wdata(cpu_req_wdata),
	  .req_byte_en(cpu_req_byte_en),
	  //中断接口
	  .intr(nb_intr),
	  .irq_lines(nb_irq_lines),
	  .isr_entry(nb_isr_entry)
	  );
   
   //北桥：两个主机口 + 十个设备端口 + 每端口 2:1 的所有权 mux。
   //桥本身**没有状态机**（只有 10 个 owner 锁存位，见 §7.2），设备一律在本文件例化。
   north_bridge_v2 nb(
		   .clk(clk), .rst(rst),

		   // ---- 主机口 0：CPU / DM ----
		   .h0_req_valid(h0_req_valid), .h0_req_we(h0_req_we),
		   .h0_req_addr(h0_req_addr),   .h0_req_wdata(h0_req_wdata),
		   .h0_req_byte_en(h0_req_byte_en),
		   .h0_req_ready(h0_req_ready), .h0_req_done(h0_req_done),
		   .h0_req_rdata(h0_req_rdata),

		   // ---- 主机口 1：DMA ----
		   .h1_req_valid(h1_req_valid), .h1_req_we(h1_req_we),
		   .h1_req_addr(h1_req_addr),   .h1_req_wdata(h1_req_wdata),
		   .h1_req_byte_en(h1_req_byte_en),
		   .h1_req_ready(h1_req_ready), .h1_req_done(h1_req_done),
		   .h1_req_rdata(h1_req_rdata),

		   // ---- 所有权 / 违规上报 ----
		   .own(own),
		   .perr_set(perr_set),       .perr_dev(perr_dev),
		   .perr_is_dma(perr_is_dma), .perr_is_cpu(perr_is_cpu),

		   // ---- 主机口 0 的事务结果，只给 DM 用（CPU 不看）----
		   // DM 就在 h0（见下面那个 mux），所以它拿到的就是"CPU 这一笔成不成"。
		   // 有了这两根线，DM 不必再自己拿一个地址上界去猜"什么是已分配"，
		   // 于是内存和 MMIO 完全平等（tops/dbg/dbg.v 文件头的"安全规则"）。
		   .h0_nodev(h0_nodev), .h0_viol(h0_viol),

		   // ---- 设备 0：block0（16K）----
		   .d0_valid(b0_valid), .d0_we(b0_we), .d0_byte_en(b0_byte_en),
		   .d0_addr(b0_addr),   .d0_wdata(b0_wdata),
		   .d0_ready(b0_ready), .d0_done(b0_done), .d0_rdata(b0_rdata),

		   // ---- 设备 1：data1（4K）----
		   .d1_valid(d1_valid), .d1_we(d1_we), .d1_byte_en(d1_byte_en),
		   .d1_addr(d1_addr),   .d1_wdata(d1_wdata),
		   .d1_ready(d1_ready), .d1_done(d1_done), .d1_rdata(d1_rdata),

		   // ---- 设备 2：data2（4K）----
		   .d2_valid(d2_valid), .d2_we(d2_we), .d2_byte_en(d2_byte_en),
		   .d2_addr(d2_addr),   .d2_wdata(d2_wdata),
		   .d2_ready(d2_ready), .d2_done(d2_done), .d2_rdata(d2_rdata),

		   // ---- 设备 3：data3（4K）----
		   .d3_valid(d3_valid), .d3_we(d3_we), .d3_byte_en(d3_byte_en),
		   .d3_addr(d3_addr),   .d3_wdata(d3_wdata),
		   .d3_ready(d3_ready), .d3_done(d3_done), .d3_rdata(d3_rdata),

		   // ---- 设备 4：data4（4K）----
		   .d4_valid(d4_valid), .d4_we(d4_we), .d4_byte_en(d4_byte_en),
		   .d4_addr(d4_addr),   .d4_wdata(d4_wdata),
		   .d4_ready(d4_ready), .d4_done(d4_done), .d4_rdata(d4_rdata),

		   // ---- 设备 5：中断控制器 ----
		   .d5_valid(ic_valid), .d5_we(ic_we), .d5_byte_en(ic_byte_en),
		   .d5_addr(ic_addr),   .d5_wdata(ic_wdata),
		   .d5_ready(ic_ready), .d5_done(ic_done), .d5_rdata(ic_rdata),

		   // ---- 设备 6：片上 usart1 ----
		   .d6_valid(uc1_valid), .d6_we(uc1_we), .d6_byte_en(uc1_byte_en),
		   .d6_addr(uc1_addr),   .d6_wdata(uc1_wdata),
		   .d6_ready(uc1_ready), .d6_done(uc1_done), .d6_rdata(uc1_rdata),

		   // ---- 设备 7：简单 GPIO ----
		   .d7_valid(gpio_valid), .d7_we(gpio_we), .d7_byte_en(gpio_byte_en),
		   .d7_addr(gpio_addr),   .d7_wdata(gpio_wdata),
		   .d7_ready(gpio_ready), .d7_done(gpio_done), .d7_rdata(gpio_rdata),

		   // ---- 设备 8：DMA 引擎寄存器窗（面向 CPU 的那一侧）----
		   .d8_valid(dma_valid), .d8_we(dma_we), .d8_byte_en(dma_byte_en),
		   .d8_addr(dma_addr),   .d8_wdata(dma_wdata),
		   .d8_ready(dma_ready), .d8_done(dma_done), .d8_rdata(dma_rdata),

		   // ---- 设备 9：总线控制寄存器（OWN / PERR）----
		   .d9_valid(bc_valid), .d9_we(bc_we), .d9_byte_en(bc_byte_en),
		   .d9_addr(bc_addr),   .d9_wdata(bc_wdata),
		   .d9_ready(bc_ready), .d9_done(bc_done), .d9_rdata(bc_rdata)
		   );

   // ---- 从机 0-4：内存，分 5 块独立 RAM（新内存图，见 north_bridge_v2.v 头部）----
   //   宽 RAM + 窗口适配器（原 hsb_ram 字节串行实现已移入 legacy/）。
   //
   //   为什么必须是 5 块**真** RAM 而不是一块 64K 切 5 个地址段：
   //   只有物理分开，CPU 在 block0 里取指/跑栈 与 DMA 在 data1-4 里搬数据
   //   才可能真并行（doc/dma-design.md §2.2/§2.3）。一块 RAM 逻辑分块的话，
   //   两边仍然争同一个 BSRAM 口，必须再加一个 RAM 口仲裁器。
   //
   //   地址怎么对上：适配器不接基址，直接吃 s_addr，自己按 AW 取低位。
   //   因为每块都比自身大小对齐，s_addr[AW+1:2] 正好是块内字偏移：
   //     block0 @0x0000  AW=12 -> addr[13:2]   data1 @0x4000 AW=10 -> addr[11:2]
   //   所以桥那边把地址原样广播就行，不需要减基址。
   //
   //   BSRAM：block0 16K = 8 块，data1-4 各 4K = 2 块，合计 16 块（原 64K 用 32 块）。
   //
   //   实例名刻意保持 `mem` 指 block0：tb 里那些 soc.mem.ram.mem[字地址] 对
   //   0x0000-0x3FFF 仍然有效。⚠ 但 block0 现在只有 4096 字，访问 0x4000 以上
   //   必须按块分派（见各 tb 的 memw()），清零循环也要从 16384 改成 4096。
   ram_win_adapter #(.AW(12), .INIT(1)) mem(.clk(clk),
		.rst(rst),
		.req_wdata(b0_wdata),
		.req_addr(b0_addr),
		.req_valid(b0_valid),
		.req_byte_en(b0_byte_en),
		.req_we(b0_we),
		.req_rdata(b0_rdata),
		.req_done(b0_done),
		.req_ready(b0_ready)
		);

   ram_win_adapter #(.AW(10)) d1(.clk(clk),
		.rst(rst),
		.req_wdata(d1_wdata),
		.req_addr(d1_addr),
		.req_valid(d1_valid),
		.req_byte_en(d1_byte_en),
		.req_we(d1_we),
		.req_rdata(d1_rdata),
		.req_done(d1_done),
		.req_ready(d1_ready)
		);

   ram_win_adapter #(.AW(10)) d2(.clk(clk),
		.rst(rst),
		.req_wdata(d2_wdata),
		.req_addr(d2_addr),
		.req_valid(d2_valid),
		.req_byte_en(d2_byte_en),
		.req_we(d2_we),
		.req_rdata(d2_rdata),
		.req_done(d2_done),
		.req_ready(d2_ready)
		);

   ram_win_adapter #(.AW(10)) d3(.clk(clk),
		.rst(rst),
		.req_wdata(d3_wdata),
		.req_addr(d3_addr),
		.req_valid(d3_valid),
		.req_byte_en(d3_byte_en),
		.req_we(d3_we),
		.req_rdata(d3_rdata),
		.req_done(d3_done),
		.req_ready(d3_ready)
		);

   ram_win_adapter #(.AW(10)) d4(.clk(clk),
		.rst(rst),
		.req_wdata(d4_wdata),
		.req_addr(d4_addr),
		.req_valid(d4_valid),
		.req_byte_en(d4_byte_en),
		.req_we(d4_we),
		.req_rdata(d4_rdata),
		.req_done(d4_done),
		.req_ready(d4_ready)
		);

   // ---- 设备 5：中断控制器 ----
   // req_write 用 `ic_we && ic_valid`（模块内部只在 if(req_valid) 里用它，
   // intr_ctrl.v:107-108），语义比"裸 we"严。
   intr_ctrl ic(.clk(clk),
		.rst(rst),
		.intr(nb_intr),
		.req_write(ic_we && ic_valid),
		.req_addr({22'h0, ic_addr[9:0]}),
		.req_wdata(ic_wdata),
		.req_valid(ic_valid),
		.irq_lines(nb_irq_lines),
		.isr_entry(nb_isr_entry),
		.req_rdata(ic_rdata),
		.req_done(ic_done),
		.req_ready(ic_ready)
		);

   // ---- 设备 6：片上串口 uart_dev ----
   //
   // 这里换掉了旧的 devices/usart/usart_ctrl.v：串口本体改成 devices/std-uart/
   // 的那份实现（与硬件调试模块 DM **共用同一份**），RX FIFO 从 32 字节扩到
   // 2048 字节（devices/fifo/，一块 18Kb BSRAM），波特率从 parameter 改成
   // **DIV 寄存器**（+0x04，位周期 = DIV+1 拍），综合后时钟变了可以直接软件重写。
   //
   // ⚠ 寄存器布局与旧 usart **不兼容**：旧的是 8 位 "+0=data / +1=cfg(clk_sw)"，
   //   新的是 32 位 "+0x00 DATA / +0x04 DIV / +0x08 STAT"。
   //   软件侧（devices/usart/*.c、virt-usart-term 的模型）已跟着改。
   //
   // 默认不定义 USE_USART 时整个设备被裁掉（常量顶替 + 引脚安全电平）。
   // 裁掉时 uc1_ready/done 恒 1、rdata 恒 0，正好是"永远立刻完成、读回 0"的从机。
`ifdef USE_USART
   wire uc1_rx_req, uc1_tx_ready;
   uart_dev uc1(.clk(clk),
		.rst(rst),
		// 面向 CPU 的总线从机口（设备 6）
		.req_valid(uc1_valid),
		.req_we(uc1_we),
		.req_addr(uc1_addr),
		.req_wdata(uc1_wdata),
		.req_rdata(uc1_rdata),
		.req_ready(uc1_ready),
		.req_done(uc1_done),
		// 串口引脚
		.tx(uart1_tx), .rx(uart1_rx),
		// 中断 / DMA 流控（北桥汇总成 irq_lines，见文件末尾）
		.rx_req(uc1_rx_req),
		.tx_ready(uc1_tx_ready)
		// baud_clk（位时钟）**不再引出到 soc 端口**：它是 uart_dev 内部
		// 的分频结果，只有"一个时钟一位"的仿真模型 virt_term 要它。
		// 仿真 tb 直接用层次引用 soc.uc1.baud_clk 取，别为它多开一个
		// 时钟输出端口（也没必要为它占一个管脚）。
		);
`else
   //条件禁用片上串口：用常量顶替，便于综合整体裁掉
   wire uc1_rx_req   = 1'b0,
	uc1_tx_ready = 1'b0;
   assign uc1_rdata = 32'h0;
   assign uc1_ready = 1'b1;
   assign uc1_done  = 1'b1;
   //串口被裁掉时把引脚置为安全电平（tx 空闲高）
   assign uart1_tx     = 1'b1;
`endif

   // ---- 设备 7：8 位准双向 GPIO ----
   // 单周期从机（ready 恒 1、done 与事务绑定）。
   // 现在要按地址分寄存器了（+0x00 ODR / +0x04 IDR），所以 addr 必须接进来
   // —— 原来只写 bit0，地址接不接都一样，现在是"不接就只认 ODR"。
   gpio_reg #(.gpio_w(8))
   gpio_dev(.clk(clk),
	     .rst(rst),
	     .req_valid(gpio_valid),
	     .req_we(gpio_we),
	     .req_addr(gpio_addr),
	     .req_wdata(gpio_wdata),
	     .req_rdata(gpio_rdata),
	     .req_ready(gpio_ready),
	     .req_done(gpio_done),
	     .gpio(gpio),
	     .odr_out(gpio_odr)
	     );

   // ---- 设备 9：总线控制寄存器（OWN / PERR）----
   // 它输出 own 给北桥，北桥回 perr_* 给它记录。
   // ⚠ 它自己的 own 位（bit9）恒 0：DMA 不能改所有权。
   bus_ctrl_reg bctl(.clk(clk),
		     .rst(rst),
		     .req_valid(bc_valid),
		     .req_we(bc_we),
		     .req_addr(bc_addr),
		     .req_wdata(bc_wdata),
		     .req_rdata(bc_rdata),
		     .req_ready(bc_ready),
		     .req_done(bc_done),
		     .own(own),
		     .perr_set(perr_set),
		     .perr_dev(perr_dev),
		     .perr_is_dma(perr_is_dma),
		     .perr_is_cpu(perr_is_cpu)
		     );

   // ---- 设备 8：DMA 引擎 ----
   // 两侧接口都在这里接上：
   //   * 面向 CPU 的一侧 = 寄存器从机口（d8，0xFFFF_FC00）
   //   * 面向设备的一侧 = 总线主机口（北桥的主机口 1）
   // 它的 perr 直接取北桥的"本拍 DMA 违规"，用来中止传输并置 STAT.err ——
   // 违规必须中止，静默继续搬是灾难（§7.3）。
   dma_ctrl dma(.clk(clk),
		.rst(rst),
		// 寄存器从机口（CPU 侧）
		.req_valid(dma_valid),
		.req_we(dma_we),
		.req_addr(dma_addr),
		.req_wdata(dma_wdata),
		.req_rdata(dma_rdata),
		.req_ready(dma_ready),
		.req_done(dma_done),
		// 总线主机口（设备侧 → 北桥主机口 1）
		.m_req_valid(h1_req_valid),
		.m_req_we(h1_req_we),
		.m_req_addr(h1_req_addr),
		.m_req_wdata(h1_req_wdata),
		.m_req_byte_en(h1_req_byte_en),
		.m_req_ready(h1_req_ready),
		.m_req_done(h1_req_done),
		.m_req_rdata(h1_req_rdata),
		// 状态 / 中断 / 违规
		.irq(dma_irq),
		.perr(perr_set && perr_is_dma),
		.busy(dma_busy)
		);

   // ---- 中断聚合 ----
   // {dma_irq, uc1_tx_ready, uc1_rx_req, exti} 是 8 位（exti 是 5 位），
   // 所以 irq[7] 是唯一的空位，正好给 DMA。**DMA 的中断号就是 7**，
   // ISR 入口表项在 intr_ctrl 偏移 0x20+4*7 = 0x3C → 绝对地址 0xFFFF_F03C。
   assign nb_irq_lines = {dma_irq, uc1_tx_ready,
			  uc1_rx_req, exti}; //cpu中断接口
   
endmodule
