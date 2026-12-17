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
