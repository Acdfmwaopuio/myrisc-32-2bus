//=============================================================================
// repro_tb.v -- 「循环被中断提前打断」的最小复现：在仿真里拿到地面真相
//
//   bash test-instr/autotest/run_repro.sh
//
// 跑 threads/repro_sim.c（C 的 busy_wait + threads/kernel.s 的调度器），
// 结果不走串口，直接读 RAM 里的 R[] / g_snap[] / g_memctr。
//
// 为什么要仿真这一份
// ------------------
//   板上量到：**同样的循环，中断关着时完全线性（65 拍/圈），中断一开就乱**
//   （跑不到指定圈数，圈数还是随机的）。汇编、编码、ABI 都逐条核过，没错。
//   仿真能给出**每一条指令的 PC 轨迹**，把"到底哪一步把执行流带偏"钉下来。
//
// 符号地址由 runner 用 +R= / +SNAP= / +TICK= / +MEM= 传进来（链接一改就变，
// 写死在 tb 里必然过期）。
//
// 输出
// ----
//   build/repro_trace.log   PC 轨迹：cyc,pc,opcode,isr_running,mpc,g_tick,
//                           isr_global_en,irqs,isr_en,iret_addr
//   控制台                  R[] / g_snap[] 实测值 + 判定
//=============================================================================
`timescale 1ns/1ps

module repro_tb;

   localparam integer MAXC = 700000;	// 超时上限（拍）

   reg clk = 1'b0;
   reg rst = 1'b1;
   always #5 clk = ~clk;

   wire [7:0] gpio;

   myrisc32_soc soc(.clk(clk), .rst(rst),
                    .uart1_tx(),
                    .uart1_rx(1'b1),
                    .exti(5'b0), .gpio(gpio));

   //-------------------------------------------------------------------
   // 符号地址 / 参数（由 runner 传进来）
   //-------------------------------------------------------------------
   integer A_R0, A_SNAP, A_TICK, A_MEM, NLOOP;
   reg [8*256-1:0] hexpath, tracepath;

   initial begin
      if (!$value$plusargs("hex=%s",   hexpath))   hexpath   = "repro_sim.words.hex";
      if (!$value$plusargs("trace=%s", tracepath)) tracepath = "repro_trace.log";
      if (!$value$plusargs("R=%d",     A_R0))   A_R0   = 0;
      if (!$value$plusargs("SNAP=%d",  A_SNAP)) A_SNAP = 0;
      if (!$value$plusargs("TICK=%d",  A_TICK)) A_TICK = 0;
      if (!$value$plusargs("MEM=%d",   A_MEM))  A_MEM  = 0;
      if (!$value$plusargs("nloop=%d", NLOOP))  NLOOP  = 2000;
      $display("  ADDR R=%0d SNAP=%0d TICK=%0d MEM=%0d nloop=%0d",
               A_R0, A_SNAP, A_TICK, A_MEM, NLOOP);
   end

   //-------------------------------------------------------------------
   // 预装程序
   //-------------------------------------------------------------------
   integer k;
   initial begin
      #1;
      for (k = 0; k < 4096; k = k + 1)
        soc.mem.ram.mem[k] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);
      #100 rst = 1'b0;
   end

   //-------------------------------------------------------------------
   // PC 轨迹
   //-------------------------------------------------------------------
   integer    cyc = 0, fd, ntr = 0;
   reg [31:0] lastpc = 32'hFFFFFFFF;
   reg        tracing = 1'b1;

   initial fd = $fopen(tracepath, "w");

   always @(posedge clk) begin
      if (!rst) begin
         cyc = cyc + 1;
         if (tracing && (soc.cu.pc_pointing !== lastpc) && (ntr < 20000)) begin
            $fdisplay(fd, "%0d,%h,%h,%h,%h,%h,%h,%h,%h,%h",
                      cyc, soc.cu.pc_pointing, soc.cu.mc_opcode,
                      soc.cu.isr_running, soc.cu.mc_mpc,
                      soc.mem.ram.mem[A_TICK >> 2],
                      soc.ic.isr_global_en, soc.ic.irqs,
                      soc.ic.isr_en, soc.cu.iret_addr_in);
            ntr = ntr + 1;
         end
         lastpc = soc.cu.pc_pointing;
      end
   end

   // 方便读的别名
   function [31:0] ramr;
      input integer byteaddr;
      ramr = soc.mem.ram.mem[byteaddr >> 2];
   endfunction

   //-------------------------------------------------------------------
   // 判定
   //-------------------------------------------------------------------
   integer i, bad, done;
   integer npass = 0, nfail = 0;

   task chk;
      input string nm;
      input        ok;
      input string note;
      begin
         if (ok) begin npass = npass + 1; $display("  PASS  %-24s %0s", nm, note); end
         else    begin nfail = nfail + 1; $display("  FAIL  %-24s %0s", nm, note); end
      end
   endtask

   initial begin
      $display("=== repro: busy_wait 在中断开着时会提前出来吗 ===");
      $display("  NLOOP=%0d", NLOOP);
      @(negedge rst);
      done = 0;
      while (cyc < MAXC && !done) begin
         @(negedge clk);
         if (ramr(A_R0 + 4*15) == 32'h5A5A) done = 1;
      end
      repeat (100) @(negedge clk);
      $fclose(fd);

      $display("  cyc=%0d  R[15]=%h（5a5a = 全跑完）  轨迹 %0d 行",
               cyc, ramr(A_R0 + 4*15), ntr);
      $display("  D nop  : done=%0d  cyc=%0d",      ramr(A_R0+0),  ramr(A_R0+4));
      $display("  A busy : cyc=%0d",                 ramr(A_R0+8));
      $display("  B count: done=%0d  cyc=%0d  tick=%0d",
               ramr(A_R0+12), ramr(A_R0+16), ramr(A_R0+20));
      $display("  E mem  : cyc=%0d  cnt=%0d",        ramr(A_R0+24), ramr(A_R0+28));

      $write("  g_snap = ");
      for (i = 0; i < 13; i = i + 1) $write("%h ", ramr(A_SNAP + 4*i));
      $write("  memctr=%0d\n", ramr(A_MEM));

      // ---- 1) 全部阶段都跑到 ----
      chk("五个阶段全跑到", ramr(A_R0+4*15) == 32'h5A5A,
          $sformatf("R[15]=%h（5a5a 才对）", ramr(A_R0+4*15)));

      // ---- 2) 循环圈数：这两条是本复现的核心判据 ----
      //   count_loop 会把它**真实**跑了多少圈报回来。少了就是被中断打断了。
      chk("D  圈数 == NLOOP", ramr(A_R0+0) == NLOOP,
          $sformatf("跑了 %0d 圈，应为 %0d（isr_trivial 只清中断、不换线程）",
                    ramr(A_R0+0), NLOOP));
      chk("B  圈数 == NLOOP", ramr(A_R0+12) == NLOOP,
          $sformatf("跑了 %0d 圈，应为 %0d（调度器 ISR 下）", ramr(A_R0+12), NLOOP));

      // ---- 3) 寄存器快照 ----
      bad = 0;
      if (ramr(A_SNAP) !== 32'd0) bad = bad + 1;
      for (i = 0; i < 12; i = i + 1)
        if (ramr(A_SNAP + 4*(1+i)) !== (32'h1004 + i)) bad = bad + 1;
      chk("reg_probe 快照全对", bad == 0,
          $sformatf("有 %0d 个不对（cnt=%h 应为 0；r4..r15 应为 1004..100f）",
                    bad, ramr(A_SNAP)));

      // ---- 4) 内存计数器跑完 ----
      chk("mem_probe 计数器归零", ramr(A_MEM) == 32'd0,
          $sformatf("残留 %0d（0 才对）", ramr(A_MEM)));

      $display("");
      $display("REPRO SUMMARY: %0d PASS, %0d FAIL", npass, nfail);
      if (nfail === 0) $display("REPRO RESULT: PASS");
      else             $display("REPRO RESULT: FAIL (%0d)", nfail);
      $finish;
   end

endmodule
