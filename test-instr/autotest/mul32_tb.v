//=============================================================================
// mul32_tb.v -- 【组件测试】multiplier_32 的 64 位积对不对
//
// 为什么单独测：ISA 层面的 `mulu` / `muliu` **只取积的低 32 位**
//   （1B-mulu / 06-muliu 的微码都只用 alu_op_mulul），所以 64 位积的高半部分
//   错了，run_muldiv.sh 那 6 项**一个都抓不到**。
//
//   而 alu.v 的 OP_MULH（get_result = mtpl_product_high）一度是取高半部分的出口 ——
//   **2026-10-18 已删除**（那个码位回收给 SEXT16，见 alu.v 头注释），所以现在
//   ISA 根本到不了高半部分。这里仍把两个半部分分开统计：mul32 模块本身保留了
//   高 32 位输出（将来加 mulhu 类指令要用），坏掉必须当场可见。
//
// 实测历史（2026-10-05）：
//   修之前：低 32 位 0 次错，高 32 位 307 个向量里错 133 次（43%）。
//   根因：mul32.v 的 `{prod_hi + multiplicand, prod_lo}` 是 32 位加法、丢进位，
//         而移位加乘法需要 65 位 {C,A,Q} 一起右移。
//
// 用法：
//   make mul32_tb        # 编译 + 跑 + 判 PASS/FAIL
// 或手动（不依赖汇编器/微码，任何目录都能跑）：
//   iverilog -g2012 -s mul32_tb -o /tmp/mul32_tb.vvp \
//            rtl-design/mul32.v test-instr/autotest/mul32_tb.v
//   vvp /tmp/mul32_tb.vvp
//
// 输出：
//   每个错例一行（最多 12 条），然后一行汇总
//   汇总: "MUL32 SUMMARY: <n> 个向量, 低 <l> 错, 高 <h> 错"
//   结论: "MUL32 RESULT: PASS" / "MUL32 RESULT: FAIL (...)"
//=============================================================================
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
