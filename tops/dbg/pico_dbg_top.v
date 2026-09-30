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
//   gpio    = pin 15   板载 LED0，CPU 用 sw 写 0xFFFF_F800 的 bit0 驱动
//   mclk    = pin 16   送给 CPU 的时钟测试点
//
// 时钟：默认把输入时钟二分频（13.5 MHz）后送给 CPU。nextpnr 报告本设计
//   fmax ≈ 26.5MHz，若输入就是 27MHz 则直连属于临界；要直连就加
//   `make user_flags="-D CLK_27M"`（dbg_reload 会自动跟着换）。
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
   output gpio,
   output mclk
   );

`ifdef CLK_27M
   wire cpu_clk = clk;              // 直连（fmax 临界）
   localparam [15:0] DBG_RELOAD = 16'd233;   // 27MHz  -> 115200
`else
   reg  clk_div = 1'b0;
   always@(posedge clk) clk_div <= ~clk_div;
   wire cpu_clk = clk_div;          // 二分频 -> 13.5MHz
   localparam [15:0] DBG_RELOAD = 16'd116;   // 13.5MHz -> 115200（+0.16%）
`endif
   assign mclk = cpu_clk;           // 时钟测试点

   //上电复位：约 256 拍后释放；按键 rst 也可复位（高有效）
   reg [7:0] rst_cnt = 8'hFF;
   always@(posedge cpu_clk)
     if(rst_cnt != 8'h00) rst_cnt <= rst_cnt - 8'h1;
   wire rst_n = rst | (rst_cnt != 8'h00);

   myrisc32_soc #(.dbg_reload(DBG_RELOAD)) soc
     (
      .clk(cpu_clk),
      .rst(rst_n),
      .exti(5'b0),
      .gpio(gpio),
      //调试链路
      .dbg_rx(dbg_rx),
      .dbg_tx(dbg_tx),
      //片上 usart 默认不打开（-D USE_USART 才开），引脚也没引出来：
      //rx 给空闲高、clkin 给 0，两个输出不管（soc 内部会被裁掉或置安全电平）
      .usart1_rx(1'b1),
      .usart1_clkin(1'b0),
      .usart1_tx(),
      .usart1_clkout()
      );

endmodule
