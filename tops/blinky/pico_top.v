// Tang Nano 20K 板级顶层 —— 引出 8 位准双向 GPIO
//
//   clk     : pin 4 （系统时钟，与 myrisc32_pico/tops/clkstep.cst 一致）
//   rst     : pin 87（按键，高有效）
//   gpio[7:0]: 8 位准双向口，引脚见 pico.cst（CPU 写 0xFFFF_F800 的 ODR，
//              读 0xFFFF_F804 的 IDR；写 0 = 强拉低，写 1 = 释放 + 弱上拉）
//   mclk    : pin 16（送给 CPU 的时钟测试点）
//
// 程序镜像由 wide_ram 的 $readmemh("/tmp/main_words.hex") 在综合时载入
// （定义 RAM_INIT 时生效），顶层 Makefile 会在综合前把 prog 指定的 hex
// 拷到 /tmp/main.hex，再用 tools/hex2words.py 转成字级 hex。
`timescale 1ns/1ps
module pico_top
  (
   input  clk,
   input  rst,
   inout [7:0] gpio,
   output mclk
   );

   wire cpu_clk = clk;              // 直连（fmax 临界）
   
   assign mclk = cpu_clk;           // 时钟测试点

   //上电复位：约 256 拍后释放；按键 rst 也可复位（高有效）
   reg [7:0] rst_cnt = 8'hFF;
   always@(posedge cpu_clk)
     if(rst_cnt != 8'h00) rst_cnt <= rst_cnt - 8'h1;
   wire rst_n = rst | (rst_cnt != 8'h00);

   myrisc32_soc soc
     (
      .clk(cpu_clk),
      .rst(rst_n),
      .exti(5'b0),
      .gpio(gpio)
      );

endmodule
