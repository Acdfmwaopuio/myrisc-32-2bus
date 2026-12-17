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
    inout [7:0]	gpio, //8 位准双向 GPIO P0（设备 7）：+0x00 ODR（写 0 强拉低 / 写 1 释放）
    inout [7:0]	gpio1,
    //GPIO 的 ODR 镜像（组合输出，**不是**引脚电平）：板级拿它去驱动 LED 之类，
    // 不必走"读引脚"那条会被准双向高阻态搅乱的路。不用就地悬空。
    output [7:0] gpio_odr,
    output [7:0] gpio1_odr,
     output        O_sdram_clk,
     output        O_sdram_cke,
     output        O_sdram_cs_n,
     output        O_sdram_cas_n,
     output        O_sdram_ras_n,
     output        O_sdram_wen_n,
     inout  [31:0] IO_sdram_dq,
     output [10:0] O_sdram_addr,
     output [1:0]  O_sdram_ba,
     output [3:0]  O_sdram_dqm,
    //调试链路（板载 USB-UART：pin 70 -> dbg_rx, pin 69 <- dbg_tx）。
    //不定义 DBG 时整块调试逻辑被裁掉，dbg_tx 恒为 1（串口空闲高）、dbg_rx 不用；
    //所以现有的 tb / pico_top 不改一行也不受影响。
    input	dbg_rx,
    output	dbg_tx
    );

   wire clk_sdram = ~clk;


   // 主机口 0：CPU / DM（北桥的两个主机口之一）
   wire        h0_req_valid, h0_req_we;
   wire [31:0] h0_req_addr, h0_req_wdata;
   wire [3:0]  h0_req_byte_en;
   wire        h0_req_ready, h0_req_done;
   wire [31:0] h0_req_rdata;

   // CPU 的总线请求先落到 cpu_req_*，再由 dbg_stop 决定谁去驱动主机口 0
   wire        cpu_req_valid, cpu_req_we;
   wire [31:0] cpu_req_addr, cpu_req_wdata;
   wire [3:0]  cpu_req_byte_en;
   // watchpoint 用的"微码想发的总线请求"（CPU 内部仲裁**之前**的三根，见 cpu 的
   //   端口列表）。没有 DBG 时这几根不落地、会被综合裁掉。
   wire        cu_wp_req_valid, cu_wp_req_we;
   wire [31:0] cu_wp_req_addr;

   // 主机口 1：DMA（北桥的另一个主机口）
   wire        h1_req_valid, h1_req_we;
   wire [31:0] h1_req_addr, h1_req_wdata;
   wire [3:0]  h1_req_byte_en;
   wire        h1_req_ready, h1_req_done;
   wire [31:0] h1_req_rdata;

   // 北桥主机口的**另一侧**（-D BUS_PIPE 时中间夹一层寄存器片）
   //   命名：h?_req_* 靠主机（CPU/DM/DMA），h?d_* 靠北桥。
   //   不插片子时两组之间只是 assign 别名，行为逐位不变。
   wire        h0d_req_valid, h0d_req_we;
   wire [31:0] h0d_req_addr, h0d_req_wdata;
   wire [3:0]  h0d_req_byte_en;
   wire        h0d_req_ready, h0d_req_done;
   wire [31:0] h0d_req_rdata;
   wire        h0d_nodev, h0d_viol;

   wire        h1d_req_valid, h1d_req_we;
   wire [31:0] h1d_req_addr, h1d_req_wdata;
   wire [3:0]  h1d_req_byte_en;
   wire        h1d_req_ready, h1d_req_done;
   wire [31:0] h1d_req_rdata;

   // 所有权 / 违规（see doc/dma-design.md §4.2 / §5.2）
   wire [15:0] own;                              // 位号 = 设备号
   wire        perr_set, perr_is_dma, perr_is_cpu;
   wire [3:0]  perr_dev;

   // 主机口 0 的事务结果：未分配 / 被 DMA 占用。北桥给，DM 用。
   wire        h0_nodev, h0_viol;

   wire [15:0] nb_irq_lines;   // 16 源，接线表见 rtl-design/irq_map.v
   wire        nb_intr;
   wire [31:0] nb_isr_entry;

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

   // 设备 10：定时器 / 计数器（**两个通道共用一个端口**，基址 0xFFFF_EC00）
   wire        tp_valid,   tp_we,   tp_ready,   tp_done;
   // SDRAM（设备 11 数据窗口 / 设备 12 配置口）—— 声明必须在北桥例化之前
   wire        sd_valid, sd_we, sd_ready, sd_done;
   wire [31:0] sd_addr, sd_wdata, sd_rdata;
   wire [3:0]  sd_byte_en;
   wire        sdc_valid, sdc_we, sdc_ready, sdc_done;
   wire [31:0] sdc_addr, sdc_wdata, sdc_rdata;
   wire [3:0]  sdc_byte_en;
   wire [31:0] tp_addr,    tp_wdata, tp_rdata;
   wire [3:0]  tp_byte_en;
   wire        timer_irq0, timer_irq1, timer_tick0, timer_tick1;
   wire [7:0]  gpio_idr;		// gpio_reg P0 的 IDR 镜像（= 同步后的引脚真实电平）
   wire [7:0]  gpio1_idr;		// gpio_reg P1 的 IDR 镜像（暂时没人读，留着给外设/调试）

   // DMA 的状态/中断（irq 走 nb_irq_lines[6]，见 rtl-design/irq_map.v）
   // dma_busy 目前**只连不读**：留作将来"冻结 DMA"（§7.6 的 Q6）和调试观察用。
   // 综合会把它优化掉，所以现在不占资源；但名字留着，免得下次要加时找不到钩子。
   wire        dma_irq, dma_busy;
      
`ifdef DBG
   wire        dbg_req_valid, dbg_req_we;
   wire [31:0] dbg_req_addr, dbg_req_wdata;
   wire [3:0]  dbg_req_byte_en;
   wire        dbg_stop, dbg_cpu_rst, cpu_ce;
   // DM ↔ CPU 的侧带调试线束（不走总线、不进内存图、不需要停机也能读）
   wire [7:0]  dbg_idx;
   wire [31:0] dbg_state, dbg_past_pc;
   wire [11:0] dbg_mpc;
   wire        dbg_rf_we, dbg_pc_we, dbg_mcrst;
   wire        dbg_rf_re;   // DM 正在读寄存器堆（让出 regf 端口 A）
   wire [3:0]  dbg_rf_wa;
   wire [31:0] dbg_rf_wd, dbg_pc_val;
   // DM ↔ CPU 的 CSR 侧带（地址 0x20-0x2F = CSR 0-15）
   wire        dbg_csr_re, dbg_csr_we;
   wire [31:0] dbg_csr_wd;
   // 调试控制台（P3.5）：指令侧 CSR 写的侧带 + 一个 ready 位（CSR 15）。
   //   con_ready 是 DM 的寄存器输出，CPU 只把它当 CSR 15 的读值；
   //   csr_iwe/iidx/iwd 是 CPU 的输出，DM 只判「号 == 15 且写脉冲上升沿」。
   wire        dbg_con_ready;
   wire        dbg_csr_iwe;
   wire [11:0] dbg_csr_iidx;
   wire [7:0]  dbg_csr_iwd;

   dbg #(.RELOAD(dbg_reload)) dm(
	     .clk(clk), .rst(rst),
	     .uart_rx(dbg_rx), .uart_tx(dbg_tx),
	     //执行控制
	     .debug_stop(dbg_stop), .cpu_rst(dbg_cpu_rst), .cpu_ce(cpu_ce),
	     //总线主机口
	     .req_valid(dbg_req_valid), .req_we(dbg_req_we),
	     .req_addr(dbg_req_addr), .req_wdata(dbg_req_wdata),
	     .req_byte_en(dbg_req_byte_en),
	     .req_ready(h0_req_ready), .req_done(h0_req_done),
	     .req_rdata(h0_req_rdata),
	     // 本笔事务成不成：由北桥当场判，DM 不再自己拿地址上界去猜
	     .req_nodev(h0_nodev), .req_viol(h0_viol),
	     // CPU 状态口 + 断点/步进比较用的信号（DM 与 CPU 同一个 clk，无跨域）
	     .dbg_idx(dbg_idx), .dbg_state(dbg_state),
	     .dbg_mpc(dbg_mpc), .dbg_past_pc(dbg_past_pc),
	     .cpu_req_valid(cu_wp_req_valid), .cpu_req_we(cu_wp_req_we),
	     .cpu_req_addr(cu_wp_req_addr), .cpu_req_wdata(cpu_req_wdata),
	     // 写口：单拍脉冲，由 DM 用逐元件 ce 精确落笔
	     .dbg_rf_we(dbg_rf_we), .dbg_rf_wa(dbg_rf_wa), .dbg_rf_wd(dbg_rf_wd),
	     .dbg_pc_we(dbg_pc_we), .dbg_pc_val(dbg_pc_val),
	     .dbg_mcrst(dbg_mcrst),
	     .dbg_rf_re(dbg_rf_re),
	     // CSR 侧带：DM 直接读写 CSR（目前只有 CSR 0 = CTX）
	     .dbg_csr_re(dbg_csr_re), .dbg_csr_we(dbg_csr_we), .dbg_csr_wd(dbg_csr_wd),
	     // 调试控制台：CPU 写 CSR 15 的侧带 → DM；DM 的 ready → CPU
	     .con_ready(dbg_con_ready),
	     .csr_iwe(dbg_csr_iwe), .csr_iidx(dbg_csr_iidx), .csr_iwd(dbg_csr_iwd)
	     );
`else
   wire        dbg_stop    = 1'b0;
   wire        dbg_cpu_rst = 1'b0;
   wire        cpu_ce      = 1'b1;
   wire        dbg_req_valid = 1'b0, dbg_req_we = 1'b0;
   wire [31:0] dbg_req_addr = 32'h0, dbg_req_wdata = 32'h0;
   wire [3:0]  dbg_req_byte_en = 4'h0;
   wire [7:0]  dbg_idx   = 8'h0;
   wire        dbg_rf_we = 1'b0, dbg_pc_we = 1'b0, dbg_mcrst = 1'b0;
   wire        dbg_rf_re = 1'b0;
   wire [3:0]  dbg_rf_wa = 4'h0;
   wire [31:0] dbg_rf_wd = 32'h0, dbg_pc_val = 32'h0;
   wire        dbg_csr_re = 1'b0, dbg_csr_we = 1'b0;
   wire [31:0] dbg_csr_wd = 32'h0;
   // 控制台：con_ready 是 CPU 的**输入**，绑 1 安全（CSR 15 读回"可以写"，
   //   写进去没有 DM 收，等于静默丢弃 —— 不会让程序卡在等待里）。
   wire        dbg_con_ready = 1'b1;
   // ⚠ 这三根也是 CPU 的**输出**，不能在这里给常量（同下面那组）。
   //   没有 DBG 时它们悬空，综合会把整条链裁掉。
   wire        dbg_csr_iwe;
   wire [11:0] dbg_csr_iidx;
   wire [7:0]  dbg_csr_iwd;
   // ⚠ 这三个是 CPU 的**输出**，不能在这里给常量 —— 那等于两个东西同时驱动
   //   同一根线（yosys 会直接报 "Cell port ... is driving constant bits"）。
   //   没有 DBG 时它们悬空，综合会把整条链裁掉。
   wire [31:0] dbg_state, dbg_past_pc;
   wire [11:0] dbg_mpc;
   assign      dbg_tx      = 1'b1;	//串口空闲高
`endif

   assign h0_req_valid   = dbg_stop ? dbg_req_valid   : cpu_req_valid;
   assign h0_req_we      = dbg_stop ? dbg_req_we      : cpu_req_we;
   assign h0_req_addr    = dbg_stop ? dbg_req_addr    : cpu_req_addr;
   assign h0_req_wdata   = dbg_stop ? dbg_req_wdata   : cpu_req_wdata;
   assign h0_req_byte_en = dbg_stop ? dbg_req_byte_en : cpu_req_byte_en;

`ifdef BUS_PIPE
   bus_reg_slice slice0(
      .clk(clk), .rst(rst),
      .u_req_valid(h0_req_valid), .u_req_we(h0_req_we),
      .u_req_addr(h0_req_addr),   .u_req_wdata(h0_req_wdata),
      .u_req_byte_en(h0_req_byte_en),
      .u_req_ready(h0_req_ready), .u_req_done(h0_req_done),
      .u_req_rdata(h0_req_rdata),
      .u_req_nodev(h0_nodev),     .u_req_viol(h0_viol),
      .d_req_valid(h0d_req_valid), .d_req_we(h0d_req_we),
      .d_req_addr(h0d_req_addr),   .d_req_wdata(h0d_req_wdata),
      .d_req_byte_en(h0d_req_byte_en),
      .d_req_ready(h0d_req_ready), .d_req_done(h0d_req_done),
      .d_req_rdata(h0d_req_rdata),
      .d_req_nodev(h0d_nodev),     .d_req_viol(h0d_viol));

   // h1（DMA）没有 nodev/viol 旁路，那两个口空着 / 接 0
   bus_reg_slice slice1(
      .clk(clk), .rst(rst),
      .u_req_valid(h1_req_valid), .u_req_we(h1_req_we),
      .u_req_addr(h1_req_addr),   .u_req_wdata(h1_req_wdata),
      .u_req_byte_en(h1_req_byte_en),
      .u_req_ready(h1_req_ready), .u_req_done(h1_req_done),
      .u_req_rdata(h1_req_rdata),
      .u_req_nodev(),             .u_req_viol(),
      .d_req_valid(h1d_req_valid), .d_req_we(h1d_req_we),
      .d_req_addr(h1d_req_addr),   .d_req_wdata(h1d_req_wdata),
      .d_req_byte_en(h1d_req_byte_en),
      .d_req_ready(h1d_req_ready), .d_req_done(h1d_req_done),
      .d_req_rdata(h1d_req_rdata),
      .d_req_nodev(1'b0),          .d_req_viol(1'b0));
`else
   // 默认：主机口与北桥**直连**，逐位等价于加片之前
   assign h0d_req_valid   = h0_req_valid;
   assign h0d_req_we      = h0_req_we;
   assign h0d_req_addr    = h0_req_addr;
   assign h0d_req_wdata   = h0_req_wdata;
   assign h0d_req_byte_en = h0_req_byte_en;
   assign h0_req_ready    = h0d_req_ready;
   assign h0_req_done     = h0d_req_done;
   assign h0_req_rdata    = h0d_req_rdata;
   assign h0_nodev        = h0d_nodev;
   assign h0_viol         = h0d_viol;

   assign h1d_req_valid   = h1_req_valid;
   assign h1d_req_we      = h1_req_we;
   assign h1d_req_addr    = h1_req_addr;
   assign h1d_req_wdata   = h1_req_wdata;
   assign h1d_req_byte_en = h1_req_byte_en;
   assign h1_req_ready    = h1d_req_ready;
   assign h1_req_done     = h1d_req_done;
   assign h1_req_rdata    = h1d_req_rdata;
`endif

   wire [31:0] cu_cpu_pc;
   wire        cu_iret_capture;
   wire        cu_iret_restore;
   wire [31:0] cu_iret_addr;

   cpu cu(
	  .clk(clk),
	  .ce(cpu_ce),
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
	  .isr_entry(nb_isr_entry),
	  .iret_addr_in(cu_iret_addr),
	  .cpu_pc(cu_cpu_pc),
	  .iret_capture(cu_iret_capture),
	  .iret_restore(cu_iret_restore),
	  //调试口
	  .dbg_idx(dbg_idx),
	  .dbg_val(dbg_state),
	  .dbg_rf_we(dbg_rf_we),
	  .dbg_rf_wa(dbg_rf_wa),
	  .dbg_rf_wd(dbg_rf_wd),
	  .dbg_pc_we(dbg_pc_we),
	  .dbg_pc_val(dbg_pc_val),
	  .dbg_mcrst(dbg_mcrst),
	  // DM 正在读寄存器堆：把 regf 端口 A 的地址让给调试索引（BSRAM 只有两个读口）
	  .dbg_sel(dbg_rf_re),
	  // DM 访问 CSR（0x20-0x2F）：读口与写口都是侧带，不走总线、不动 cpu_ce
	  .dbg_csr_re(dbg_csr_re),
	  .dbg_csr_we(dbg_csr_we),
	  .dbg_csr_wd(dbg_csr_wd),
	  // 调试控制台（P3.5）：CSR 15 = 写一个字符 / 读 ready
	  .dbg_con_ready(dbg_con_ready),
	  .dbg_csr_iwe(dbg_csr_iwe),
	  .dbg_csr_iidx(dbg_csr_iidx),
	  .dbg_csr_iwd(dbg_csr_iwd),
	  .dbg_mpc(dbg_mpc),
	  .dbg_past_pc(dbg_past_pc),
	  // watchpoint 用：微码侧的请求意图（仲裁前），见 cpu 端口列表
	  .dbg_cpu_req_valid(cu_wp_req_valid),
	  .dbg_cpu_req_we(cu_wp_req_we),
	  .dbg_cpu_req_addr(cu_wp_req_addr)
	  );

   //北桥：两个主机口 + 十个设备端口 + 每端口 2:1 的所有权 mux。
   //桥本身**没有状态机**（只有 10 个 owner 锁存位，见 §7.2），设备一律在本文件例化。
   north_bridge_v2 nb(
		   .clk(clk), .rst(rst),

		   // 主机口 0：CPU / DM
		   .h0_req_valid(h0d_req_valid), .h0_req_we(h0d_req_we),
		   .h0_req_addr(h0d_req_addr),   .h0_req_wdata(h0d_req_wdata),
		   .h0_req_byte_en(h0d_req_byte_en),
		   .h0_req_ready(h0d_req_ready), .h0_req_done(h0d_req_done),
		   .h0_req_rdata(h0d_req_rdata),

		   // 主机口 1：DMA
		   .h1_req_valid(h1d_req_valid), .h1_req_we(h1d_req_we),
		   .h1_req_addr(h1d_req_addr),   .h1_req_wdata(h1d_req_wdata),
		   .h1_req_byte_en(h1d_req_byte_en),
		   .h1_req_ready(h1d_req_ready), .h1_req_done(h1d_req_done),
		   .h1_req_rdata(h1d_req_rdata),

		   // 所有权 / 违规上报
		   .own(own),
		   .perr_set(perr_set),       .perr_dev(perr_dev),
		   .perr_is_dma(perr_is_dma), .perr_is_cpu(perr_is_cpu),

		   .h0_nodev(h0d_nodev), .h0_viol(h0d_viol),

		   // 设备 0：block0（16K）
		   .d0_valid(b0_valid), .d0_we(b0_we), .d0_byte_en(b0_byte_en),
		   .d0_addr(b0_addr),   .d0_wdata(b0_wdata),
		   .d0_ready(b0_ready), .d0_done(b0_done), .d0_rdata(b0_rdata),

		   // 设备 1：data1（8K @0x4000-0x5FFF）
		   .d1_valid(d1_valid), .d1_we(d1_we), .d1_byte_en(d1_byte_en),
		   .d1_addr(d1_addr),   .d1_wdata(d1_wdata),
		   .d1_ready(d1_ready), .d1_done(d1_done), .d1_rdata(d1_rdata),

		   // 设备 2：data2（8K @0x6000-0x7FFF）
		   .d2_valid(d2_valid), .d2_we(d2_we), .d2_byte_en(d2_byte_en),
		   .d2_addr(d2_addr),   .d2_wdata(d2_wdata),
		   .d2_ready(d2_ready), .d2_done(d2_done), .d2_rdata(d2_rdata),

		   // 设备 3：data3（8K @0x8000-0x9FFF）
		   .d3_valid(d3_valid), .d3_we(d3_we), .d3_byte_en(d3_byte_en),
		   .d3_addr(d3_addr),   .d3_wdata(d3_wdata),
		   .d3_ready(d3_ready), .d3_done(d3_done), .d3_rdata(d3_rdata),

		   // 设备 4：data4（8K @0xA000-0xBFFF）
		   .d4_valid(d4_valid), .d4_we(d4_we), .d4_byte_en(d4_byte_en),
		   .d4_addr(d4_addr),   .d4_wdata(d4_wdata),
		   .d4_ready(d4_ready), .d4_done(d4_done), .d4_rdata(d4_rdata),

		   // 设备 5：中断控制器
		   .d5_valid(ic_valid), .d5_we(ic_we), .d5_byte_en(ic_byte_en),
		   .d5_addr(ic_addr),   .d5_wdata(ic_wdata),
		   .d5_ready(ic_ready), .d5_done(ic_done), .d5_rdata(ic_rdata),

		   // 设备 6：片上 usart1
		   .d6_valid(uc1_valid), .d6_we(uc1_we), .d6_byte_en(uc1_byte_en),
		   .d6_addr(uc1_addr),   .d6_wdata(uc1_wdata),
		   .d6_ready(uc1_ready), .d6_done(uc1_done), .d6_rdata(uc1_rdata),

		   // 设备 7：简单 GPIO
		   .d7_valid(gpio_valid), .d7_we(gpio_we), .d7_byte_en(gpio_byte_en),
		   .d7_addr(gpio_addr),   .d7_wdata(gpio_wdata),
		   .d7_ready(gpio_ready), .d7_done(gpio_done), .d7_rdata(gpio_rdata),

		   // 设备 8：DMA 引擎寄存器窗（面向 CPU 的那一侧）
		   .d8_valid(dma_valid), .d8_we(dma_we), .d8_byte_en(dma_byte_en),
		   .d8_addr(dma_addr),   .d8_wdata(dma_wdata),
		   .d8_ready(dma_ready), .d8_done(dma_done), .d8_rdata(dma_rdata),

		   // 设备 9：总线控制寄存器（OWN / PERR）
		   .d9_valid(bc_valid), .d9_we(bc_we), .d9_byte_en(bc_byte_en),
		   .d9_addr(bc_addr),   .d9_wdata(bc_wdata),
		   .d9_ready(bc_ready), .d9_done(bc_done), .d9_rdata(bc_rdata),

		   // 设备 10：定时器 / 计数器（两通道一个端口）
		   .d10_valid(tp_valid), .d10_we(tp_we), .d10_byte_en(tp_byte_en),
		   .d10_addr(tp_addr),   .d10_wdata(tp_wdata),
		   .d10_ready(tp_ready), .d10_done(tp_done), .d10_rdata(tp_rdata),

		   // 设备 11：SDRAM 数据窗口（0x0080_0000-0x00FF_FFFF，8MB）
		   //      字节窗口语义：非对齐访问由设备侧保证（移位在 sdram_dev 里做）
		   .d11_valid(sd_valid), .d11_we(sd_we), .d11_byte_en(sd_byte_en),
		   .d11_addr(sd_addr),   .d11_wdata(sd_wdata),
		   .d11_ready(sd_ready), .d11_done(sd_done), .d11_rdata(sd_rdata),

		   // 设备 12：SDRAM 配置口（0xFFFF_E800，4 个寄存器）
		   .d12_valid(sdc_valid), .d12_we(sdc_we), .d12_byte_en(sdc_byte_en),
		   .d12_addr(sdc_addr),   .d12_wdata(sdc_wdata),
		   .d12_ready(sdc_ready), .d12_done(sdc_done), .d12_rdata(sdc_rdata)
		   );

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

   ram_win_adapter #(.AW(11)) d1(.clk(clk),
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

   ram_win_adapter #(.AW(11)) d2(.clk(clk),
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

   ram_win_adapter #(.AW(11)) d3(.clk(clk),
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

   ram_win_adapter #(.AW(11)) d4(.clk(clk),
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

   // 设备 5：中断控制器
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
		.req_ready(ic_ready),
		// 中断返回地址：寄存器在本模块，MMIO 0x3E0 可读可写
		.cpu_pc(cu_cpu_pc),
		.iret_capture(cu_iret_capture),
		// 中断使能随 iret 恢复：MMIO 0x3E4 写"下一次 iret 之后"的值
		.iret_restore(cu_iret_restore),
		.iret_addr(cu_iret_addr)
		);

`ifdef USE_USART
   wire uc1_rx_req, uc1_tx_ready, uc1_tx_empty;
   wire uc1_irq_rx, uc1_irq_tx;   // UART RX/TX 缓冲区水位中断（各占一个号）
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
		// DMA 流控用的两态（中断不走这里：见 irq_map.v 的 RX/TX 水位）
		.rx_req(uc1_rx_req),
		.tx_ready(uc1_tx_ready),
		.tx_empty(uc1_tx_empty),
		// 中断：RX/TX 各一根电平线（+0x18/+0x1C 可配水位）
		.irq_rx(uc1_irq_rx),
		.irq_tx(uc1_irq_tx)
		);
`else
   //条件禁用片上串口：用常量顶替，便于综合整体裁掉
   wire uc1_rx_req   = 1'b0,
	uc1_tx_ready = 1'b0,
	uc1_tx_empty = 1'b0,
	uc1_irq_rx   = 1'b0,
	uc1_irq_tx   = 1'b0;
   assign uc1_rdata = 32'h0;
   assign uc1_ready = 1'b1;
   assign uc1_done  = 1'b1;
   //串口被裁掉时把引脚置为安全电平（tx 空闲高）
   assign uart1_tx     = 1'b1;
`endif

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
	     .gpio0(gpio),
	     .gpio1(gpio1),
	     .odr0_out(gpio_odr),
	     .idr0_out(gpio_idr),	// 给定时器的计数输入用，见下面 cnt_in0/1
	     .odr1_out(gpio1_odr),
	     .idr1_out(gpio1_idr)
	     );

   // 设备 9：总线控制寄存器（OWN / PERR）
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

   hsbus_timer_pair tp(.clk(clk),
		       .rst(rst),
		       .req_valid(tp_valid),
		       .req_we(tp_we),
		       .req_addr(tp_addr),
		       .req_wdata(tp_wdata),
		       .req_rdata(tp_rdata),
		       .req_ready(tp_ready),
		       .req_done(tp_done),
		       .cnt_in0(~gpio_idr[0]),
		       .cnt_in1(~gpio_idr[1]),
		       .irq0(timer_irq0), .irq1(timer_irq1),
		       .tick0(timer_tick0), .tick1(timer_tick1)
		       );

   sdram_dev #(.FREQ(27_000_000)) sdram(
      .clk(clk), .clk_sdram(clk_sdram), .rst(rst),
      // 数据口（设备 11）：字节窗口语义
      .d_valid(sd_valid), .d_we(sd_we), .d_addr(sd_addr), .d_wdata(sd_wdata),
      .d_byte_en(sd_byte_en), .d_rdata(sd_rdata), .d_ready(sd_ready),
      .d_done(sd_done), .d_status(),
      // 配置口（设备 12）：REF_PERIOD / REF_FORCE / STATUS / REF_DONE
      .c_valid(sdc_valid), .c_we(sdc_we), .c_addr(sdc_addr), .c_wdata(sdc_wdata),
      .c_rdata(sdc_rdata), .c_ready(sdc_ready), .c_done(sdc_done), .c_status(),
      // 颗粒引脚（板级直连，见 dbg.cst 里的 SIP 键合脚）
      .SDRAM_DQ(IO_sdram_dq), .SDRAM_A(O_sdram_addr), .SDRAM_BA(O_sdram_ba),
      .SDRAM_nCS(O_sdram_cs_n), .SDRAM_nWE(O_sdram_wen_n),
      .SDRAM_nRAS(O_sdram_ras_n), .SDRAM_nCAS(O_sdram_cas_n),
      .SDRAM_CLK(O_sdram_clk), .SDRAM_CKE(O_sdram_cke), .SDRAM_DQM(O_sdram_dqm),
      .sdram_accepting(), .sdram_busy()
      );


   irq_map u_irq_map
     (
      .exti(exti),
      .timer0_irq(timer_irq0),
      .timer1_irq(timer_irq1),
      .uart1_rx_wmk(uc1_irq_rx),
      .uart1_tx_wmk(uc1_irq_tx),
      .dma_irq(dma_irq),
      .irq_lines(nb_irq_lines)
      );


endmodule
