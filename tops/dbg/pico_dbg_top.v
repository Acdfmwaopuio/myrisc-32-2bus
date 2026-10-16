// Tang Nano 20K 板级顶层 —— 带硬件调试模块（DM）的 CPU
//
// 与 tops/blinky/pico_top.v 只有三处差别：
//   1. 多引出两条调试串口的线（dbg_rx / dbg_tx），接板载调试器的 UART 通道；
//   2. rst 用 pin 88 —— blinky 那份写的 87 是错的（tops/uart-test/uart_test.cst
//      顶部有记录：用 87 时外壳会被反复复位）；
//   3. 把 dbg_reload 按实际 CPU 时钟算好传进去。
//
//   clk     = pin 4    27 MHz 晶振
//   rst     = pin 88   KEY，板上有下拉，按下为高
//   dbg_rx  = pin 70   调试器 -> FPGA（已由 tops/uart-mem 实测连通）
//   dbg_tx  = pin 69   FPGA -> 调试器（同上）
//   gpio[7:0]= 8 位准双向口（引脚见 dbg.cst）。CPU 写 0xFFFF_F800 的 ODR、
//             读 0xFFFF_F804 的 IDR：写 0 = 强拉低，写 1 = 释放 + 弱上拉
//             （板载 LED 是低电平点亮，但本板卡的 gpio 已经全部改到排针上）
//   uart1_rx= pin 74   片上 usart RX（只有 -D USE_USART 才真的编进去）
//   uart1_tx= pin 73   片上 usart TX（不定义 USE_USART 时恒为 1 = 空闲高）
//  （没有 mclk 这种时钟测试点了：不需要为它占一个管脚。）
//
// 时钟：**默认直连 pin4 的 27MHz**（与 tops/blinky/pico_top.v 一致），
//   dbg_reload = 233（27MHz 下 115200）。
//
//   ⚠ 时序账（nextpnr 在 27MHz 直连下的实测）：
//       Max frequency for clock     'cpu_clk' : 64.23 MHz
//       Max frequency for clock 'soc.cpu_clk' : 21.43 MHz   <- 瓶颈
//     即 CPU 那个域按时序分析只有 21.43MHz，**27MHz 是超预算的**；但板上实测
//     功能正常（DM 可用、下载/运行程序都对）。模型偏保守的原因：soc.cpu_clk 是
//     soc_v2.v 里 `clk | dbg_stop` 的**门控时钟**，在 nextpnr 里成了一个独立
//     时钟域，还要和 cpu_clk 做跨域分析。
//
//   ✅ 已修：那个门控结果现在**推上全局时钟网**（`-D BUFG_CLK`，见 soc_v2.v）。
//      起因是那一步 PnR 直接**出不了比特流**：
//          ERROR: Hold/min time violation for clock 'posedge soc.cpu_clk'
//          clk-skew -1.96  Net soc.cpu_clk (41,16) -> (29,31)
//          （打穿 soc.cu.data_temp[1].CE，总计 -0.32ns）
//      根因是 `clk | dbg_stop` 只是**一个或门的输出**，布线器把它当普通信号布，
//      跨列偏斜 ~2ns。和下面 CLK_DIV2 那条路踩的是**同一个坑**（那里 -0.85ns）。
//      加 BUFG 之后偏斜降到全局网量级，而且"第二个时钟域"也一起消失，
//      fmax 数字才是真的。
//      （另一条更彻底的路是把门控换成**时钟使能**，但设计文档 §3.1 明确否过：
//        要在每个时序模块里逐个门住写使能，漏一个就是"半冻结"。没走那条。）
//
//   要 13.5MHz 就加 `make user_flags="-D CLK_DIV2"`（dbg_reload 会自动跟着换）。
//   ⚠ 但那条路（fabric DFF 分频 + BUFG）**在板上实测不出时钟**：PnR 通过、
//     比特流也出来了，可 LED 常亮不闪、调试串口零回音；同一批引脚换成 27MHz
//     直连就一切正常，所以问题确认在派生时钟这条路上。留着只作对照，
//     真要 13.5MHz 请改用 rPLL（见 /home/user/srcs/fpga-learn/mysrcs/my-ta20k-rpll）。
//
// 上板怎么用（DM 在 soc_v2 里由 `ifdef DBG` 打开，本板卡的 Makefile 固定开）：
//   1. 主机发 HALT  -> CPU 时钟被钳住，状态保留
//   2. 主机发 BURST_W 把程序 hex 流式写进 RAM
//   3. 主机发 RESET  -> CPU 从 PC=0 跑刚下载的镜像
//   于是"改程序 → 重跑"不再需要重综合 + 烧板。
//
// 注意：下面那条 `$readmemh("/tmp/main.hex")` 仍然在，它是**上电缺省镜像**
//   （prog 指定的 hex 在综合前被拷到 /tmp/main.hex）。留着它，板子单独上电
//   还能跑旧程序；下载只是把 RAM 覆盖掉，出问题可以一键退回老流程。
`timescale 1ns/1ps
module pico_dbg_top
  (
   input  clk,
   input  rst,
   input  dbg_rx,
   output dbg_tx,
   //片上串口（只有 -D USE_USART 才真的编进去；不定义时 uart1_tx 恒 1、uart1_rx 不用）
   input  uart1_rx,
   output uart1_tx,
   inout  [7:0] gpio,
   // GPIO 的第二口 P1（同一 GPIO 设备的 +0x08 ODR / +0x0C IDR）：
   //   P1[0]=pin83 SDIO_CLK / P1[1]=pin82 SDIO_CMD / P1[2]=pin84 SDIO_D0
   //   P1[3]=pin81 SDIO_D3  / P1[4]=pin85 SDIO_D1  / P1[5]=pin80 SDIO_D2
   //   P1[6]=pin30 / P1[7]=pin31（引到排针）
   // 即 P1[3:0] 正好是一整套 SPI（SCK/MOSI/MISO/CS），P1[5:4] 是 SPI 模式
   // 不用、但要保持高的 D1/D2。详见 tops/dbg/dbg.cst 与 devices/sd-spi/sd_pins.h。
   inout  [7:0] gpio1,
   //gpio[3:0] 的 ODR 镜像 -> 板载 LED0..LED3（低电平点亮：ODR=0 亮）
   output [5:0] led,
   // ---- 片上 SDRAM（Tang Nano 20K = GW2AR：SDRAM die 与 FPGA die 同封装）----
   // 端口名与参考工程 sdram-32b-ctrl 一致 ⇒ 那份 cst 里的 55 行 **SIP 键合脚**
   // 可以整段照贴（换行位置都不用动）。见 doc/sdram-integration.md §5/§6。
   // ⚠ SDRAM_CLK 由 soc_v2 内部的 clk 取反生成，不是这里送进去的。
   output        O_sdram_clk,
   output        O_sdram_cke,
   output        O_sdram_cs_n,
   output        O_sdram_cas_n,
   output        O_sdram_ras_n,
   output        O_sdram_wen_n,
   inout  [31:0] IO_sdram_dq,
   output [10:0] O_sdram_addr,
   output [1:0]  O_sdram_ba,
   output [3:0]  O_sdram_dqm
   );

`ifdef CLK_DIV2
   // ---- 非默认：二分频 -> 13.5MHz。⚠ 这条路实测在板上不出时钟，只作对照 ----
   //
   // 历史：直接拿 fabric 里一个触发器的输出当全芯片时钟（`clk_div <= ~clk_div`
   // 然后 `wire cpu_clk = clk_div`），布线器会把它当**普通信号**布，跨列偏斜
   // 实测可达 0.85ns。这个偏斜打穿了 rst_cnt 这种相邻位计数器的 hold 检查：
   // 那次 PnR 报了 2 个 hold 违例，`clk-skew -0.85ns`，而数据通路本身有
   // +0.77ns 正裕量 —— 即**逻辑完全够用，坏的是时钟**。
   // （hold 违例与频率无关，是竞争条件，所以**不能靠降频绕过**，只能修时钟。）
   //
   // 后来改成过 BUFG，PnR 确实过了、比特流也出来了，但板上 LED 常亮不闪、
   // 调试串口零回音 —— 整块 cpu_clk 域冻住。同一批引脚用 27MHz 直连一切正常，
   // 所以问题确认在"派生时钟"这条路上，不在引脚、也不在复位。
   // 要 13.5MHz 请改用 rPLL，别再走这里。
   //
   // 综合时 BUFG 由 yosys 的 Gowin 原语库提供；iverilog 没有那个库，
   // 仿真替身在 rtl-design/sim_cells.v（用 `__ICARUS__` 包着，对综合透明）。
   reg  clk_div_i = 1'b0;
   always@(posedge clk) clk_div_i <= ~clk_div_i;
   wire clk_div;
   BUFG bufg_clkdiv (.I(clk_div_i), .O(clk_div));
   wire cpu_clk = clk_div;          // 二分频 -> 13.5MHz
   localparam [15:0] DBG_RELOAD = 16'd116;   // 13.5MHz -> 115200（+0.16%）
`else
   wire cpu_clk = clk;              // 默认：直连 pin4 的 27MHz，本来就在全局时钟网上
   localparam [15:0] DBG_RELOAD = 16'd233;   // 27MHz -> 115200
`endif

   //上电复位：约 256 拍后释放；按键 rst 也可复位（高有效）
   reg [7:0] rst_cnt = 8'hFF;
   always@(posedge cpu_clk)
     if(rst_cnt != 8'h00) rst_cnt <= rst_cnt - 8'h1;
   wire rst_n = rst | (rst_cnt != 8'h00);

   wire [7:0] gpio_odr, gpio1_odr;

   myrisc32_soc #(.dbg_reload(DBG_RELOAD)) soc
     (
      .clk(cpu_clk),
      .rst(rst_n),
      .exti(5'b0),
      //gpio
      .gpio(gpio),
      .gpio_odr(gpio_odr),
      .gpio1(gpio1),
      .gpio1_odr(gpio1_odr),
      //调试链路
      .dbg_rx(dbg_rx),
      .dbg_tx(dbg_tx),
      .uart1_rx(uart1_rx),
      .uart1_tx(uart1_tx)
      ,
      // SDRAM 颗粒脚（引脚见 dbg.cst 的 SIP 键合段）
      .O_sdram_clk(O_sdram_clk),   .O_sdram_cke(O_sdram_cke),
      .O_sdram_cs_n(O_sdram_cs_n), .O_sdram_cas_n(O_sdram_cas_n),
      .O_sdram_ras_n(O_sdram_ras_n), .O_sdram_wen_n(O_sdram_wen_n),
      .IO_sdram_dq(IO_sdram_dq),   .O_sdram_addr(O_sdram_addr),
      .O_sdram_ba(O_sdram_ba),     .O_sdram_dqm(O_sdram_dqm)
      );

   //面板指示：ODR 是确定的 0/1（推挽输出），LED 低电平点亮
   assign led[3:0] = gpio_odr[3:0]; 
   assign led[5:4] = gpio1_odr[7:6]; 
endmodule
