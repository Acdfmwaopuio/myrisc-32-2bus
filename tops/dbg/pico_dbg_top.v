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
   inout  [7:0] gpio1,
   //gpio[3:0] 的 ODR 镜像 -> 板载 LED0..LED3（低电平点亮：ODR=0 亮）
   output [5:0] led,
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
