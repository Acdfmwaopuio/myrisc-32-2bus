//=============================================================================
// link2_tb.v -- 端到端：**跨目标文件链接**的 C 和汇编，真的能互相调用
//
//   bash test-instr/autotest/run_link2.sh        <- 用这个，别单独跑 vvp
//
// 判据（全看内存里的"物证"，不信程序自报）
// ----------------------------------------
//   mem[0x100] = 0x1111   C 的 main 跑到了
//   mem[0x101] = 0x1106   asm_helper(5) 的返回值
//                             = ((5+1) + 0x100) + 0x1000
//                                ^c_callback  ^汇编加的标志
//                             —— 这一格同时证明了 **C -> 汇编 -> C 两次跨 .mo 调用
//                             都真的执行了**，而且实参和返回值都没被吞掉
//   mem[0x102] = 6        汇编透传给 c_callback 的实参（证明实参跨 .mo 传对了）
//   mem[0x103] = 0x2222   结束标志，没它说明程序卡住了
//   全程 0 次总线违规（写错地址是"静默成功"，必须显式盯）
//
// 为什么这一格能同时证明两件事
// ---------------------------
//   0x1106 这个数**只能**由两条路径都走通才凑得出来：
//     0x106 = 6 + 0x100   <- c_callback 必须真的被汇编调到
//     +0x1000             <- 汇编里的加法必须真的执行
//   任何一段没执行，值都对不上。
//
// 输出：每条 "  PASS/FAIL  <name>  <说明>"
//       汇总 "LINK2 SUMMARY: <pass>/<total> PASS, <fail> FAIL"
//       结论 "LINK2 RESULT: PASS" / "LINK2 RESULT: FAIL (...)"
//       run_link2.sh 以退出码 0/1 反映结论
//=============================================================================
`timescale 1ns/1ps

module link2_tb;

   localparam integer MAXC = 200000;	// 超时上限；正常几百拍就够

   reg clk = 1'b0;
   reg rst = 1'b1;
   always #5 clk = ~clk;

   wire [7:0] gpio;

   myrisc32_soc soc(.clk(clk), .rst(rst),
                    .uart1_tx(),
                    .uart1_rx(1'b1),
                    .exti(5'b0), .gpio(gpio));

   //---- 总线违规计数：写错地址是"静默成功"，必须显式盯 ----
   integer nviol = 0;
   reg     perr_d = 1'b0;
   always @(posedge clk) begin
      perr_d <= soc.nb.perr_set;
      if (soc.nb.perr_set && !perr_d) nviol = nviol + 1;
   end

   //---- 记分 ----
   integer npass = 0, nfail = 0;
   task chk;
      input string nm;
      input        ok;
      input string note;
      begin
         if (ok) begin npass = npass + 1;
            $display("  PASS  %-24s %0s", nm, note); end
         else begin nfail = nfail + 1;
            $display("  FAIL  %-24s %0s", nm, note); end
      end
   endtask

   //---- 预装程序（block0 只有 4096 字）----
   reg [8*256-1:0] hexpath;
   integer         k;

   initial begin
      if (!$value$plusargs("hex=%s", hexpath)) hexpath = "link2.words.hex";
      #1;
      for (k = 0; k < 4096; k = k + 1)
        soc.mem.ram.mem[k] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);
      #100 rst = 1'b0;
   end

   //---- 主流程 ----
   integer    cyc;
   reg [31:0] w100, w101, w102, w103;

   initial begin
      $display("=== link2: 跨 .mo 链接（C <-> 汇编 双向调用）===");

      @(negedge rst);
      cyc  = 0;
      w103 = 32'h0;
      while (w103 !== 32'h2222 && cyc < MAXC) begin
         @(negedge clk);
         cyc  = cyc + 1;
         w103 = soc.mem.ram.mem[16'h0103];
      end

      w100 = soc.mem.ram.mem[16'h0100];
      w101 = soc.mem.ram.mem[16'h0101];
      w102 = soc.mem.ram.mem[16'h0102];

      $display("  跑完用 %0d 拍；mem[0x100..0x10C] = %h %h %h %h",
               cyc, w100, w101, w102, w103);

      chk("程序跑完（结束标志）", w103 === 32'h00002222,
          $sformatf("mem[0x103]=%h 期望 2222（没到 = 卡住/超时）", w103));

      chk("C 的 main 跑到了", w100 === 32'h00001111,
          $sformatf("mem[0x100]=%h 期望 1111", w100));

      chk("C->汇编->C 两次跨 .mo", w101 === 32'h00001106,
          $sformatf("mem[0x101]=%h 期望 1106 = (5+1+0x100)+0x1000", w101));

      chk("实参跨 .mo 传对", w102 === 32'h00000006,
          $sformatf("mem[0x102]=%h 期望 6", w102));

      chk("全程无总线违规", nviol === 0,
          $sformatf("nviol=%0d", nviol));

      $display("");
      $display("LINK2 SUMMARY: %0d PASS, %0d FAIL", npass, nfail);
      if (nfail === 0)
        $display("LINK2 RESULT: PASS");
      else
        $display("LINK2 RESULT: FAIL (%0d)", nfail);
      $finish;
   end

endmodule
