`timescale 1ns/1ps

module mul32_tb;

   localparam integer NVEC = 307;   // 7 个边界 + 300 个伪随机

   reg         clk = 0, rst = 1, start = 0;
   reg  [31:0] a = 0, b = 0;
   wire [31:0] lo, hi;
   wire        done;

   always #5 clk = ~clk;

   multiplier_32 dut(.clk(clk), .rst(rst), .ce(1'b1), .start(start),
                     .multiplicand_in(a), .multiplier_in(b),
                     .product_low(lo), .product_high(hi), .done(done));

   integer     n, low_err, high_err, shown, maxcyc;
   reg  [31:0] lfsr = 32'h1234_5678;
   reg  [63:0] exp;

   // 一次乘法：等 done（done 是电平，保持到 start 撤下）
   task one;
      input [31:0] x;
      input [31:0] v;
      integer      cyc;
      begin
         @(negedge clk);
         a = x; b = v; start = 1'b1;
         @(negedge clk);
         start = 1'b0;
         cyc = 0;
         while (!done && cyc < 200) begin @(posedge clk); cyc = cyc + 1; end
         if (cyc > maxcyc) maxcyc = cyc;
         exp = {32'd0, x} * {32'd0, v};       // 64 位上下文，避免 32x32 截断
         if ({hi, lo} !== exp) begin
            if (lo  !== exp[31:0])  low_err  = low_err  + 1;
            if (hi  !== exp[63:32]) high_err = high_err + 1;
            if (shown < 12) begin
               $display("  错  %08X * %08X -> %08X_%08X  期望 %08X_%08X",
                        x, v, hi, lo, exp[63:32], exp[31:0]);
               shown = shown + 1;
            end
         end
         n = n + 1;
      end
   endtask

   task next_rand;
      output [31:0] v;
      begin
         lfsr = {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
         v = lfsr;
      end
   endtask

   integer i;
   reg [31:0] r;

   initial begin
      n = 0; low_err = 0; high_err = 0; shown = 0; maxcyc = 0;

      $display("=== multiplier_32：64 位积（%0d 个向量）===", NVEC);

      rst = 1; repeat (4) @(posedge clk); rst = 0; repeat (2) @(posedge clk);

      // ── 边界：专门挑会让"高半部分加法"进位的 ──
      one(32'hFFFFFFFF, 32'hFFFFFFFF);   // 全 1（旧版就是这里丢进位）
      one(32'hFFFFFFFF, 32'h00000002);
      one(32'h80000000, 32'h80000000);
      one(32'hFFFFFFFF, 32'h00000000);   // 乘 0
      one(32'h7FFFFFFF, 32'h7FFFFFFF);
      one(32'h00010000, 32'h00010000);
      one(32'hFFFFFFFF, 32'h0000FFFF);

      // ── 伪随机 ──
      for (i = 0; i < NVEC - 7; i = i + 1) begin
         next_rand(r);
         one(r, r ^ 32'hA5A5_5A5A);
      end

      $display("");
      $display("  共 %0d 个向量：低 32 位错 %0d，高 32 位错 %0d（最长 %0d 拍）",
               n, low_err, high_err, maxcyc);
      $display("MUL32 SUMMARY: %0d 个向量, 低 %0d 错, 高 %0d 错",
               n, low_err, high_err);

      if (low_err == 0 && high_err == 0)
        $display("MUL32 RESULT: PASS");
      else if (low_err == 0)
        $display("MUL32 RESULT: FAIL (只有高 32 位错 -> mulu/muliu 看不出来，OP_MULH 会错)");
      else
        $display("MUL32 RESULT: FAIL (低 32 位也错 -> mulu/muliu 本身就坏了)");
      $finish;
   end

endmodule
