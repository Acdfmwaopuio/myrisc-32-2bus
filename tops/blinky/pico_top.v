// Tang Nano 20K 板级顶层 —— 只引出一个 GPIO
//
//   clk  : pin 4 （系统时钟，与 myrisc32_pico/tops/clkstep.cst 一致）
//   rst  : pin 87（按键，高有效）
//   gpio : pin 15（唯一引出的 GPIO，由 CPU 用 sw 写 0x0001_0800 的 bit0 驱动）
//   mclk : pin 16（送给 CPU 的时钟测试点）
//
// 时钟：默认把输入时钟二分频后送给 CPU。nextpnr 报告本设计
//   fmax ≈ 26.5MHz，若输入就是 27MHz 则直连属于临界；
//   要直连就加 -D CLK_27M（见 tops/Makefile 的 extra_flags）。
//
// 默认（不定义 USE_USART / USE_MULDIV）时片上 usart 与乘除法都被裁掉，
// 需要时给 yosys 加 -D USE_USART / -D USE_MULDIV 打开。
//
// 程序镜像由 virt_sram 的 $readmemh("/tmp/main.hex") 在综合时载入，
// tops/Makefile 会在综合前把 prog 指定的 hex 拷到 /tmp/main.hex。
`timescale 1ns/1ps
module pico_top
  (
   input  clk,
   input  rst,
   output gpio,
   output mclk
   );

`ifdef CLK_27M
   wire cpu_clk = clk;              // 直连（fmax 临界）
`else
   reg  clk_div = 1'b0;
   always@(posedge clk) clk_div <= ~clk_div;
   wire cpu_clk = clk_div;          // 二分频
`endif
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
