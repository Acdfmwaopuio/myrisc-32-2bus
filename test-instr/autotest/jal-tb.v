//=============================================================================
// jal-tb.v —— jal 返回地址回写的回归测试
//
// 为什么要有这个 tb
// -----------------
//   仓库里**所有**程序都只用 `jal zero` 当跳转（往 r0 写 0 没有副作用），所以
//   2F-jal 的写回字丢掉整个 abus_sel 字段这个 bug（微码源里用了不存在的宏
//   `abus_sel_dtmp`，预处理器不展开也不报错）在现有测试里**结构上就看不见**。
//   这个 tb 跑一支真的做函数调用的程序，把它堵上。
//
// 被测程序
// --------
//   tops/dbg/prog/jal_call.s（仿真与板上共用同一份），把三件事写进 RAM：
//     0x1000 = r1（jal 存下来的返回地址）      期望 0x00000008
//     0x1004 = 0x11（执行流回到了调用点后面）    期望 0x00000011
//     0x1008 = 0x22（被调函数执行了）            期望 0x00000022
//   返回地址坏掉（r1 = 0）时，`jalr zero, r1, 0` 会跳回 0 重启，
//   于是 **0x1004 永远不会被写** —— 这一笔是二值判据，不依赖时序。
//
// 运行（或直接 make jal-tb）
// -------------------------
//   tools/assembler/bin/myrisc32-none-abi-as -i tops/dbg/prog/jal_call.s \
//        -o /tmp/main.hex -f hex
//   iverilog -D test -I rtl-design -s jal_tb -o /tmp/jal_tb.vvp <srcs> tbs/jal-tb.v
//   cd <仓库根> && vvp /tmp/jal_tb.vvp
//
//   * 程序走 virt_sram 的 /tmp/main.hex 约定，与其它 tb 一致；
//   * -D test 必须带上：virt_sram 会先把 RAM 清零，否则程序没写过的字是 x，
//     判据就没意义了；
//   * vvp 必须从仓库根跑：mcode_ctrl_v2.v 用 ./data/mcode_init.hex 相对路径。
//=============================================================================
`timescale 1ns/1ps
module jal_tb;

   reg clk = 0, rst = 1;
   always #5 clk = ~clk;

   wire [7:0] gpio;   // 8 位准双向 GPIO

   myrisc32_soc soc
     (
      .clk(clk), .rst(rst),
      .usart1_tx(), .usart1_clkout(),
      .usart1_rx(1'b1),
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

      r1v = soc.cu.rf.regs[1];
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
