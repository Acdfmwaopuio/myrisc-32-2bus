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
                          //                        +0x04 IDR（引脚真实电平）
                          //基址 0xFFFF_F800（偏移 -0x800），弱上拉在板级 .cst 里
    //GPIO 的第二口 P1（**同一个设备 7**，不是新设备）：+0x08 ODR / +0x0C IDR。
    //北桥按 addr[14:10] 把整个 0xFFFF_F800 槽都译给设备 7，所以加这一口不必动北桥。
    //本板卡把 P1[5:0] 接板载 TF 卡槽、P1[7:6] 引排针，见 tops/dbg/dbg.cst。
    inout [7:0]	gpio1,
    //GPIO 的 ODR 镜像（组合输出，**不是**引脚电平）：板级拿它去驱动 LED 之类，
    // 不必走"读引脚"那条会被准双向高阻态搅乱的路。不用就地悬空。
    output [7:0] gpio_odr,
    output [7:0] gpio1_odr,
     // ---- 片上 SDRAM（Tang Nano 20K 是 GW2AR：SDRAM die 与 FPGA die 封装在一起）----
     // 端口名刻意与参考工程 sdram-32b-ctrl 的顶层一致，这样那份 cst 里的 55 行
     // **SIP 键合脚**（IO_LOC 用 IOR11B/IOL13A 这类封装内坐标，不占 package 脚）可以
     // 整段照贴进 tops/dbg/dbg.cst。见 doc/sdram-integration.md §6。
     // ⚠ SDRAM_CLK **不从这里进**：它由 clk 取反生成（见下面的 clk_sdram）——
     //   为什么不是同相直连、也不是非得 PLL，见 doc/sdram-integration.md §5。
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

   // SDRAM 的转发时钟：与 clk 差半个周期（颗粒在它上升沿采命令/DQ，
   // 半周期相移把采样点摆到数据窗口正中）。取反只能"延迟"，所以实际相移
   // 只会 ≥180°，不会退化成同相 —— 同相会结构性错位，见 §5.1。
   // 27MHz 下半周期 18.5ns，取反 LUT+布线+IO 再吃 2~5ns，余量仍有 14~20ns。
   wire clk_sdram = ~clk;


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
   // watchpoint 用的"微码想发的总线请求"（CPU 内部仲裁**之前**的三根，见 cpu 的
   //   端口列表）。没有 DBG 时这几根不落地、会被综合裁掉。
   wire        cu_wp_req_valid, cu_wp_req_we;
   wire [31:0] cu_wp_req_addr;

   // ---- 主机口 1：DMA（北桥的另一个主机口）----
   wire        h1_req_valid, h1_req_we;
   wire [31:0] h1_req_addr, h1_req_wdata;
   wire [3:0]  h1_req_byte_en;
   wire        h1_req_ready, h1_req_done;
   wire [31:0] h1_req_rdata;

   // ---- 北桥主机口的**另一侧**（-D BUS_PIPE 时中间夹一层寄存器片）----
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
   //         8 dma_ctrl / 9 bus_ctrl_reg / 10 timers（两个通道一个端口）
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

   // DMA 的状态/中断（irq 走 nb_irq_lines[7]，见文件末尾）
   // dma_busy 目前**只连不读**：留作将来"冻结 DMA"（§7.6 的 Q6）和调试观察用。
   // 综合会把它优化掉，所以现在不占资源；但名字留着，免得下次要加时找不到钩子。
   wire        dma_irq, dma_busy;
      
   // ---- 调试模块（DM）：第二总线主机 + CPU 停机控制 ----
   //
   // P3：`debug_stop` 不再去门控时钟，而是变成 CPU 的**时钟使能**（`cpu_ce`）。
   //   门控时钟那条路整条撤掉（连同 -D BUFG_CLK 和 BUFG）—— 理由（doc §3.1b）：
   //     ① 门控结果是一个新时钟域，断点比较器要跨它；
   //     ② 它必须推全局时钟网，否则这块板子上真的出不了比特流（§7.3 实测）；
   //     ③ 钳住之后 `~cpu_clk` 没有沿，**写寄存器根本做不到**。
   //   `dbg_stop` 仍然保留，它现在只做两件事：给主机口 0 的 mux 选主、
   //   以及 DM 自己判 NOT_HALT。
`ifdef DBG
   wire        dbg_req_valid, dbg_req_we;
   wire [31:0] dbg_req_addr, dbg_req_wdata;
   wire [3:0]  dbg_req_byte_en;
   wire        dbg_stop, dbg_cpu_rst, cpu_ce;
   // ---- DM ↔ CPU 的侧带调试线束（不走总线、不进内存图、不需要停机也能读）----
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
   // 不定义 DBG：调试模块整块裁掉，综合结果与加调试之前一致。
   // 所有 dbg_* 都声明成常量 —— 下面的 mux / CPU 例化因此在两种配置下都能编过，
   // 而且这些常量会被综合直接折叠掉，不产生任何逻辑。
   //   cpu_ce 恒 1 ⇒ CPU 一直跑，与"没有调试模块"逐位相同。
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

   //========================================================================
   // 总线寄存器片：切点在「主机（CPU/DM/DMA）↔ 北桥主机口」之间。
   //
   // 目的：切断"设备读 mux → 主机"那条组合通路（fmax 关键路径候选）。
   // ⚠ 必须是**对称**的整条事务缓冲，不能只给 ready/done/rdata 打拍 ——
   //   理由与两个失败变体的实测见 rtl-design/bus_reg_slice.v 文件头，以及
   //   agent/握手总线协议.md 的「陷阱」一节。
   //
   // ⚠ 代价：每个总线事务 +1 拍（取指 / load / store / DMA 全受影响），CPI 会涨。
   //   **2026-10-09 起它是板级默认开关** —— `make -C tops/dbg full` 会带上它
   //   （当轮实测 fmax 39.73 -> 61.85 MHz，把 27MHz 直连下的时序余量从 1.47x
   //   抬到 2.29x）。
   //   ⚠ 61.85MHz 是 2026-10-09 那一轮**最后一次提交（cfb7cf8）**的实测，是这套
   //     SoC 目前摸到过的**上限**，**不是 HEAD 的值**：之后加的寄存器组（32 组）/
   //     CSR / 调试器 CSR 窗口把资源顶到 LUT4 66%，HEAD（2026-10-11）实测
   //     46.42MHz（余量 1.72x），21.54ns 里 73% 是布线。它现在是否还划算，
   //     值得用 `make full bus_pipe_flag=` 单变量复验一次。
   //   关掉：`make full bus_pipe_flag=`；A/B 对照：
   //     EXTRA_DEFS="-D BUS_PIPE" bash test-instr/autotest/run.sh
   //   ⚠ 27MHz 下它其实让吞吐降 8%（2.44 -> 2.24 MIPS），盈亏平衡在 29.4MHz ——
   //     详细账目见 tops/dbg/Makefile 里 `bus_pipe_flag` 那一段。
   //========================================================================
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

   // ---- CPU 一律吃自由时钟，停走由 `cpu_ce` 决定 ----
   //   P3 之前这里是 `wire cpu_clk = clk | dbg_stop`（门控时钟），现在整条撤掉。
   //   为什么换（doc §3.1b）：
   //     * 门控结果是个**新的时钟域**，断点比较器、寄存器写入都要跨它；
   //     * 它必须推 BUFG，否则 nextpnr 直接报 hold 违约出不了比特流（§7.3 实测）；
   //     * 致命的一条：钳在 1 时 `~cpu_clk` 没有沿，而 regf/pcptr 的写口都在
   //       那个沿上 —— "写一个寄存器"根本做不到。
   //   换成 ce 之后逐拍等价：`ce` 是 DM 在 posedge 打的寄存器，撤掉它的那个上升沿
   //   照样发生（块里读到沿前的旧值 1），紧跟的下降沿被冻住，与"钳在 1"一样。
   //   验收判据是 autotest 的 IPC 表**逐位不变**。
   //
   //   ⚠ DM / 北桥 / 内存必须留在自由时钟上（现在它们和 CPU 本来就是同一个时钟，
   //     这条约束自动成立，不需要再靠"门控只加在 cpu 上"来维持）。
   //
   // ---- 中断返回地址（iret_addr）：寄存器在 intr_ctrl，CPU 只借用一个输入 ----
   //   这两根去 intr_ctrl、一根回 CPU：
   //     cu_cpu_pc       CPU 取指地址     → intr_ctrl  （**组合直通**，供硬件捕获）
   //     cu_iret_capture 接受中断那一拍    → intr_ctrl  （**组合**单周期脉冲）
   //     cu_iret_addr    intr_ctrl 的寄存器 → CPU        （iret 微码 bus_sel=2 / 调试口 0x18）
   //   ⚠ 前两根必须组合直通 —— 见 cpu_2bus_ver.v 里 assign 处的说明。
   //
   //   再加一根：iret 那一拍 → intr_ctrl，让它**随 iret 恢复中断使能**
   //   （isr_global_en <= iret_glb_en，0x3E4）。同样必须组合直通。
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
	  .irq_lines(nb_irq_lines),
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

		   // ---- 主机口 0：CPU / DM ----
		   .h0_req_valid(h0d_req_valid), .h0_req_we(h0d_req_we),
		   .h0_req_addr(h0d_req_addr),   .h0_req_wdata(h0d_req_wdata),
		   .h0_req_byte_en(h0d_req_byte_en),
		   .h0_req_ready(h0d_req_ready), .h0_req_done(h0d_req_done),
		   .h0_req_rdata(h0d_req_rdata),

		   // ---- 主机口 1：DMA ----
		   .h1_req_valid(h1d_req_valid), .h1_req_we(h1d_req_we),
		   .h1_req_addr(h1d_req_addr),   .h1_req_wdata(h1d_req_wdata),
		   .h1_req_byte_en(h1d_req_byte_en),
		   .h1_req_ready(h1d_req_ready), .h1_req_done(h1d_req_done),
		   .h1_req_rdata(h1d_req_rdata),

		   // ---- 所有权 / 违规上报 ----
		   .own(own),
		   .perr_set(perr_set),       .perr_dev(perr_dev),
		   .perr_is_dma(perr_is_dma), .perr_is_cpu(perr_is_cpu),

		   // ---- 主机口 0 的事务结果，只给 DM 用（CPU 不看）----
		   // DM 就在 h0（见下面那个 mux），所以它拿到的就是"CPU 这一笔成不成"。
		   // 有了这两根线，DM 不必再自己拿一个地址上界去猜"什么是已分配"，
		   // 于是内存和 MMIO 完全平等（tops/dbg/dbg.v 文件头的"安全规则"）。
		   .h0_nodev(h0d_nodev), .h0_viol(h0d_viol),

		   // ---- 设备 0：block0（16K）----
		   .d0_valid(b0_valid), .d0_we(b0_we), .d0_byte_en(b0_byte_en),
		   .d0_addr(b0_addr),   .d0_wdata(b0_wdata),
		   .d0_ready(b0_ready), .d0_done(b0_done), .d0_rdata(b0_rdata),

		   // ---- 设备 1：data1（8K @0x4000-0x5FFF）----
		   .d1_valid(d1_valid), .d1_we(d1_we), .d1_byte_en(d1_byte_en),
		   .d1_addr(d1_addr),   .d1_wdata(d1_wdata),
		   .d1_ready(d1_ready), .d1_done(d1_done), .d1_rdata(d1_rdata),

		   // ---- 设备 2：data2（8K @0x6000-0x7FFF）----
		   .d2_valid(d2_valid), .d2_we(d2_we), .d2_byte_en(d2_byte_en),
		   .d2_addr(d2_addr),   .d2_wdata(d2_wdata),
		   .d2_ready(d2_ready), .d2_done(d2_done), .d2_rdata(d2_rdata),

		   // ---- 设备 3：data3（8K @0x8000-0x9FFF）----
		   .d3_valid(d3_valid), .d3_we(d3_we), .d3_byte_en(d3_byte_en),
		   .d3_addr(d3_addr),   .d3_wdata(d3_wdata),
		   .d3_ready(d3_ready), .d3_done(d3_done), .d3_rdata(d3_rdata),

		   // ---- 设备 4：data4（8K @0xA000-0xBFFF）----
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
		   .d9_ready(bc_ready), .d9_done(bc_done), .d9_rdata(bc_rdata),

		   // ---- 设备 10：定时器 / 计数器（两通道一个端口）----
		   .d10_valid(tp_valid), .d10_we(tp_we), .d10_byte_en(tp_byte_en),
		   .d10_addr(tp_addr),   .d10_wdata(tp_wdata),
		   .d10_ready(tp_ready), .d10_done(tp_done), .d10_rdata(tp_rdata),

		   // ---- 设备 11：SDRAM 数据窗口（0x0080_0000-0x00FF_FFFF，8MB）----
		   //      字节窗口语义：非对齐访问由设备侧保证（移位在 sdram_dev 里做）
		   .d11_valid(sd_valid), .d11_we(sd_we), .d11_byte_en(sd_byte_en),
		   .d11_addr(sd_addr),   .d11_wdata(sd_wdata),
		   .d11_ready(sd_ready), .d11_done(sd_done), .d11_rdata(sd_rdata),

		   // ---- 设备 12：SDRAM 配置口（0xFFFF_E800，4 个寄存器）----
		   .d12_valid(sdc_valid), .d12_we(sdc_we), .d12_byte_en(sdc_byte_en),
		   .d12_addr(sdc_addr),   .d12_wdata(sdc_wdata),
		   .d12_ready(sdc_ready), .d12_done(sdc_done), .d12_rdata(sdc_rdata)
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
   //     block0       @0x0000  AW=12 -> addr[13:2]（16K）
   //     data1-4 各 8K @0x4000/0x6000/0x8000/0xA000 AW=11 -> addr[12:2]
   //   所以桥那边把地址原样广播就行，不需要减基址。
   //
   //   BSRAM：block0 16K = 8 块（4096×4，满块），data1-4 各 8K = 4 块
   //   （2048×9，满块），合计 **24 块**。
   //   ⚠ 这里曾经写着"data1-4 各 4K = 2 块，合计 16 块"—— 那是错的：4K 深度
   //     （1024 字）下每个字节写组只有 1024×9 = 半块可用，实际是 4 块/4K。
   //     8K 深（2048 字）才让每块 2048×9 装满。见 doc/dma-design.md §3.4。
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
		.req_ready(ic_ready),
		// 中断返回地址：寄存器在本模块，MMIO 0x3E0 可读可写
		.cpu_pc(cu_cpu_pc),
		.iret_capture(cu_iret_capture),
		// 中断使能随 iret 恢复：MMIO 0x3E4 写"下一次 iret 之后"的值
		.iret_restore(cu_iret_restore),
		.iret_addr(cu_iret_addr)
		);

   // ---- 设备 6：片上串口 uart_dev ----
   //
   // 这里换掉了旧的 legacy/usart/usart-controller.v：串口本体改成 devices/std-uart/
   // 的那份实现（与硬件调试模块 DM **共用同一份**），RX/TX **各**一块 2048 字节
   // FIFO（devices/fifo/，2047 可用，各占一块 18Kb BSRAM；旧 RX 只有 32 字节），
   // 波特率从 parameter 改成 **DIV 寄存器**（+0x04，位周期 = DIV+1 拍），
   // 综合后时钟变了可以直接软件重写。
   //
   // ⚠ 寄存器布局与旧 usart **不兼容**：旧的是 8 位 "+0=data / +1=cfg(clk_sw)"，
   //   新的是 32 位 "+0x00 DATA / +0x04 DIV / +0x08 STAT"。
   //   软件侧（legacy/usart/*.c、virt-usart-term 的模型）已跟着改。
   //
   // 默认不定义 USE_USART 时整个设备被裁掉（常量顶替 + 引脚安全电平）。
   // 裁掉时 uc1_ready/done 恒 1、rdata 恒 0，正好是"永远立刻完成、读回 0"的从机。
`ifdef USE_USART
   wire uc1_rx_req, uc1_tx_ready, uc1_tx_empty;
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
		.tx_ready(uc1_tx_ready),
		.tx_empty(uc1_tx_empty)
		// baud_clk（位时钟）**不再引出到 soc 端口**：它是 uart_dev 内部
		// 的分频结果，只有"一个时钟一位"的仿真模型 virt_term 要它。
		// 仿真 tb 直接用层次引用 soc.uc1.baud_clk 取，别为它多开一个
		// 时钟输出端口（也没必要为它占一个管脚）。
		);
`else
   //条件禁用片上串口：用常量顶替，便于综合整体裁掉
   wire uc1_rx_req   = 1'b0,
	uc1_tx_ready = 1'b0,
	uc1_tx_empty = 1'b0;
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
	     .gpio0(gpio),
	     .gpio1(gpio1),
	     .odr0_out(gpio_odr),
	     .idr0_out(gpio_idr),	// 给定时器的计数输入用，见下面 cnt_in0/1
	     .odr1_out(gpio1_odr),
	     .idr1_out(gpio1_idr)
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

   // ---- 设备 10：定时器 / 计数器（两个通道共用一个总线口）----
   // 基址 0xFFFF_EC00：+0x00..+0x0C 通道 0、+0x10..+0x1C 通道 1（+0x20 以上空槽）。
   // 为什么两个通道一个端口：北桥的设备端口是**结构性资源**（端口列表写死、
   // 还要同时改 N_DEV/own_eff/拼接，见 north_bridge_v2.v 的 N_DEV 注释），
   // 而一个通道只是 ~70 FF —— 详见 devices/timers/ 的文件头。
   //
   // ── 计数输入从哪来：GPIO 的 IDR（不是 ODR！）且**反相一次** ──────────────
   //   cnt_in0 <- ~idr[0]（gpio[0] / 引脚 79）    cnt_in1 <- ~idr[1]（gpio[1] / 引脚 86）
   //
   //   * 用 **IDR** 而不是 ODR：ODR 是"我打算驱什么"，写 1 时引脚是释放的、
   //     真实电平由外部决定；拿 ODR 当输入等于对着自己的输出计数。IDR 是引脚
   //     的**真实（且已两级同步）电平**，才是"数外部事件"要的东西。
   //   * **反相一次**：这两根脚按板上约定**空闲 = 高**（外部把它拉高；两个
   //     .cst 都刻意**不使能内部上拉**，理由见那两份文件的注释），反相之后
   //     定时器看到的信号**空闲 = 0，来事件才变 1**，与"计数输入平时为低"
   //     的直觉一致。
   //     ⚠ 因此板上必须**由外部提供高电平**（上拉电阻 / 推挽驱动）。没有它，
   //       引脚悬空、idr 读回随机值，计数器既数不清也没法去抖。
   //   * 数**哪条沿**由软件定（CTRL.EDGE），硬件只把极性摆正：
   //       EDGE=0（上升沿 = ~idr 上升）：引脚 高→低，即**拉低/按下**那一下
   //       EDGE=1（下降沿 = ~idr 下降）：引脚 低→高，即**释放/松开**那一下
   //     ⚠ 一个完整的"拉低再释放"脉冲在两种设置下都只算 **1** 个数；
   //       区别只在"信号一直按着不放"时算不算 —— EDGE=0 立刻算，EDGE=1 等松开。
   //       本 SoC 的默认用法（timer_cpu 用例）按需求配 EDGE=1。
   //   * **软件顺序不能反**：先写 ODR 位 = 1 **释放**引脚（否则输出级把引脚强拉低，
   //     计数器什么也看不到），**再**写 CTRL.EN=1 使能。反过来的话，"释放"这一下
   //     本身就是一个下降沿（~idr 由 1→0），会被多算一个数。
   //   * gpio[0] 在板子上还接着 WS2812 的 DIN（流水灯板），gpio[1] 是排针：
   //     当计数输入用时请把 ODR 那两位保持 1（释放）；软件再拿它们当输出去驱动
   //     WS2812/别的负载，就会把自己驱的波形数进去。
   //   * 抖动：机械触点的抖动会 1:1 变成计数（定时器不做滤波），先用软件去抖。
   //
   // tick0/1 目前没人用（留给将来的 DMA 触发 / 示波器测试点）。接成命名线而不是
   //   直接悬空，是为了让 tb 能用 soc.timer_tick0 直接看到它；综合会按未使用裁掉。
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

   // ---- 设备 11/12：片上 SDRAM（devices/sdram/sdram_dev.v）----
   // 三层：窗口层（字节地址/非对齐）→ 字级层（对齐字+字节使能）→ sdram_32b。
   // 地址分配与"为什么是两个口"见 north_bridge_v2.v 的设备表 / doc/sdram-integration.md。
   // 上电后约 5415 拍（200.6us）数据口才 ready —— 这段时间访问 SDRAM 会停在
   // ready 握手上（不是报错，是协议规定的等 ready），要避开就先读配置口 STATUS.init_done。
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


   // ---- 中断聚合 ----
   // 位号 = intr_ctrl 的 irq_lines 位 = 中断号：
   //   0 : exti[0] | timer_irq0      ← 定时器通道 0 并到 irq0
   //   1 : exti[1] | timer_irq1      ← 定时器通道 1 并到 irq1
   //   2..3 : exti[2..3]             （外部中断输入，原样）
   //   4 : exti[4] | uc1_tx_done_evt ← **UART 发送排空**（tx_empty 的上跳沿脉冲）
   //   5 : uc1_rx_req   6 : uc1_tx_ready   7 : dma_irq
   // {dma_irq, uc1_tx_ready, uc1_rx_req, exti} 本来是 8 位（exti 是 5 位），
   // 刚好占满，所以定时器只能借 0/1、UART 的"发送完成"只能借 exti[4]。
   // **DMA 的中断号是 7**，ISR 入口表项在 intr_ctrl 偏移
   // 0x20+4*7 = 0x3C → 绝对地址 0xFFFF_F03C；UART 发送完成（irq4）的表项在
   // 0x20+4*4 = 0x30 → 0xFFFF_F030。
   //
   // ⚠ 0/1/4 都是**线与（OR）**不是独占：exti[n] 原来的用途（板级/MCU 拉高
   //   制造确定性中断，见 test-instr/autotest/intr_cpu_tb.v）没有丢，定时器/
   //   UART 只是并到同一条线上。代价是**这几个中断号不再能区分来源** —— ISR
   //   要么读 intr_ctrl 的挂起位、要么读外设自己的状态才能分辨是谁。
   //   定时器没使能、UART 没发送时 irq 恒 0，所以不碰它们的老程序一字不变。
   //
   // 为什么第 4 位送的是**脉冲**而不是 tx_empty 电平：
   //   tx_empty 在"没东西发"时恒为 1。如果直接把电平接进来，用 intr_ctrl 的
   //   **电平触发**模式(默认)会一 W1C 就重新触发 —— 和当年 tx_ready 当 irq 是
   //   同一个坑。做成 1 拍上升沿脉冲后：
   //     * 电平模式：挂起一次，W1C 后没有新的沿，不会风暴；
   //     * 上跳沿模式：等价，也对。
   //   代价：intr_ctrl 只在 `isr_global_en & isr_en[4]` 都开着时采 irq_lines，
   //   所以"关着中断时发完的"这次事件会丢 —— 需要可靠判定就用 STAT[5] 轮询。
   //   复位值取 1（不是 0）：tx_empty 在复位态本来就是 1，取 0 会在上电第一拍
   //   白送一个假"发送完成"。
   reg uc1_tx_empty_q;
   always @(posedge clk)
     if (rst) uc1_tx_empty_q <= 1'b1;
     else     uc1_tx_empty_q <= uc1_tx_empty;
   wire uc1_tx_done_evt = uc1_tx_empty & ~uc1_tx_empty_q;

   assign nb_irq_lines = {dma_irq, uc1_tx_ready,
			  uc1_rx_req, exti[4] | uc1_tx_done_evt,
			  exti[3:2],
			  exti[1] | timer_irq1,
			  exti[0] | timer_irq0};
   
endmodule
