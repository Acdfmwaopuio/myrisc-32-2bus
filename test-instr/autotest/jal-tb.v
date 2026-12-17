`timescale 1ns/1ps
module jal_tb;

   reg clk = 0, rst = 1;
   always #5 clk = ~clk;

   wire [7:0] gpio;   // 8 位准双向 GPIO

   myrisc32_soc soc
     (
      .clk(clk), .rst(rst),
      .uart1_tx(),
      .uart1_rx(1'b1),
      .exti(5'b0), .gpio(gpio)
      );

   integer errors = 0;

   // 宽 RAM 是字数组（soc.mem.ram.mem[字地址]），这里按字节读（小端）
   function [7:0] ramb;
      input [31:0] a;
      ramb = soc.mem.ram.mem[a[15:2]] >> (8*a[1:0]);
   endfunction

   // 从片上 RAM 里取出一个小端 32 位字
   task rd32;
      input  [15:0] a;
      output [31:0] v;
      begin
         v = {ramb(a+3), ramb(a+2), ramb(a+1), ramb(a)};
      end
   endtask

   task chk;
      input [31:0] got;
      input [31:0] exp;
      input [63:0] name;
      begin
         if (got === exp)
            $display("ok   %s = 0x%08x", name, got);
         else begin
            $display("FAIL %s = 0x%08x （期望 0x%08x）", name, got, exp);
            errors = errors + 1;
         end
      end
   endtask

   reg [31:0] w1000, w1004, w1008, r1v;

   initial begin
      $display("=== jal_tb: jal 返回地址回写 回归测试 ===");
      #100 rst = 0;
      repeat (2000) @(posedge clk);     // 程序末尾是死循环，跑够时间就行

      r1v = soc.cu.rf.u_ram.mem[1];
      rd32(16'h1000, w1000);
      rd32(16'h1004, w1004);
      rd32(16'h1008, w1008);

      // jal 在 0x04，所以返回地址 = 0x08（也就是标签 after 的地址）
      chk(r1v,   32'h0000_0008, "r1      ");
      chk(w1000, 32'h0000_0008, "m1000   ");
      chk(w1004, 32'h0000_0011, "m1004   ");   // 返回地址坏掉时这一笔永远写不上
      chk(w1008, 32'h0000_0022, "m1008   ");

      if (errors == 0) $display("=== PASS ===");
      else             $display("=== FAIL: %0d 项 ===", errors);
      $finish;
   end

endmodule
