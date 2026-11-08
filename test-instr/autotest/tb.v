//=============================================================================
// tb.v -- I/R 型指令微码回归测试台（配合 test_ir.asm）
//
// 用法：不要单独跑 vvp，用同目录的 run.sh（它会汇编 + 编译 + 从仓库根运行）。
//   原因：mcode_ctrl_v2.v 用相对路径 ./data/mcode_init.hex 载入微码，
//         vvp 必须从仓库根执行；run.sh 已经处理。
//
// 波形：导出到 +vcd= 指定的路径（run.sh 传 build/autotest.vcd）。
//       只导关键信号（PC / 微码控制器 / IR / 译码 / ALU / 寄存器写口 / 总线），
//       故意不导 64KB SRAM 和微码 BRAM，否则 VCD 会非常大。
//
// 工作方式（**不使用 sw/lw/分支**，避免未修改的指令干扰）：
//   1. 上电前把 test_ir.asm 的 hex 预装进 SoC 的 virt_sram（先整块清零）。
//   2. 释放复位，读**寄存器堆**：
//        r15 == 0xAA（marker A）时抓 r3..r14（12 条结果）
//        r15 == 0xBB（marker B）时抓 r3..r9 （7 条结果）
//   3. 与 expected[] 比对。
//
// 输出：
//   每条:  "  PASS  <name>  r<N> got=0x... [exp=0x...]"
//   汇总:  "AUTOTEST SUMMARY: <pass>/19 PASS, <fail> FAIL"
//   结论:  "AUTOTEST RESULT: PASS" 或 "AUTOTEST RESULT: FAIL (...)"
//   IPC :  "=== IPC 统计 ..." 表（每指令类型的 CPI / IPC）
//          加 +ipc_trace 逐条打印；run.sh 可透传：bash run.sh +ipc_trace
//   run.sh 以退出码 0/1 反映结论。
//=============================================================================
`timescale 1ns/1ps

module autotest_tb;

   localparam integer N     = 19;
   localparam integer NPHA  = 12;                 // Phase A 条数（Phase B 为 N-NPHA）
   localparam [31:0]  MARK_A = 32'h000000AA;      // r15 的 marker A
   localparam [31:0]  MARK_B = 32'h000000BB;      // r15 的 marker B
   localparam integer MAXC   = 50000;             // 超时周期数

   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   myrisc32_soc soc(.clk(clk), .rst(rst));

   reg [8*256-1:0] hexpath;
   reg [8*256-1:0] vcdpath;
   integer         i, k, cyc, rn;
   integer         npass, nfail;
   reg [31:0]      expected [0:N-1];
   reg [8*24-1:0]  names    [0:N-1];
   reg [31:0]      got      [0:N-1];

   //========================================================================
   // IPC 统计（每指令类型）
   //   边界判据**不能**用 tbs/cputb.v:10 的 req_ready && step==0 && opcode!=0：
   //   等 ALU 的指令（mul/div）第一字就是 mc_wait_alu_done，mpc 原地保持，
   //   于是 step 恒为 0，那个判据会在整个等待期每拍触发一次。
   //   这里改用 get_instr_opcode —— 取指公操作最后一行(mpc==1)打出的寄存器
   //   （2026-11 取指预取后 IF 就是 2 个字，见 mcode_srcs/00-0-ifetch-public-operate-nop）
   //   脉冲，每取一条指令恰好一次。
   //   注意边界那拍 pc.pointing 已经指向下一条（取指时就 +4 了），
   //   所以本条的地址 = pc.pointing - 4。
   //   相邻两次边界的拍数差 = 前一条指令的实际吞吐代价（含它自己的取指），
   //   指令名直接从边界的 id.instruct 解出，不依赖 asm 的行序；
   //   想加/换被测指令只管改 test_ir.asm，这里不用跟着改。
   //
   //   注意：lw/sw 现在也是固定拍数（宽 RAM 一次访问 2~3 拍），但它会随对齐/
   //   访存宽度变化，本表仍不含；test_ir.asm 也刻意不使用访存/分支指令。
   //   nop 是伪指令（编码为 addi r0,r0,0），单列一档，不混进 addi。
   //========================================================================
   localparam [7:0] KEY_NOP = 8'hFF;      // nop 的单独档位

   integer    ipc_cyc [0:255];            // 每档累计拍数
   integer    ipc_cnt [0:255];            // 每档执行次数
   integer    cyc_cnt = 0;                // 全局拍计数
   integer    prev_cyc = -1;              // 上次边界的拍号（-1 = 还没见到）
   integer    ipc_tot_cyc = 0, ipc_tot_cnt = 0;
   integer    if_cyc = 0, body_cyc = 0;   // 取指公操作拍数 / 指令体拍数
   reg [31:0] prev_instr = 0;             // 上次边界取到的指令字
   reg [31:0] prev_pc    = 0;
   reg        ipc_en    = 0;              // marker B 之后停表
   reg        ipc_trace = 0;              // +ipc_trace 时逐条打印
   integer    ipc_i, ipc_d;
   reg [7:0]  ipc_k;
   real       ipc_cpi, ipc_val;

   // 一次"取指结束、新指令开始"的边界：每取一条指令恰好一个脉冲
   wire ifetch_bnd = soc.cu.mc.get_instr_opcode;

   // 指令字 → 统计档位（= opcode 字节；nop 走 KEY_NOP）
   function [7:0] ipc_key(input [31:0] w);
      if (w == 32'h00000001) ipc_key = KEY_NOP;   // addi r0,r0,0 == nop
      else                   ipc_key = w[7:0];
   endfunction

   // 档位 → 助记符（6 字符以内）
   function [8*6-1:0] ipc_name(input [7:0] key);
      case (key)
        KEY_NOP: ipc_name = "nop";
        8'h01:   ipc_name = "addi";
        8'h02:   ipc_name = "shli";
        // 0x03 原 roli（已删）；0x19/0x1E 是新增的 srai/sra
        8'h04:   ipc_name = "subi";
        8'h05:   ipc_name = "lui";
        8'h06:   ipc_name = "muliu";
        8'h07:   ipc_name = "diviu";
        8'h08:   ipc_name = "remiu";
        8'h11:   ipc_name = "add";
        8'h12:   ipc_name = "cmp";
        8'h13:   ipc_name = "and";
        8'h14:   ipc_name = "or";
        8'h15:   ipc_name = "shl";
        // 0x16 原 rol（已删）
        8'h17:   ipc_name = "sub";
        8'h18:   ipc_name = "xor";
        8'h19:   ipc_name = "srai";
        8'h1A:   ipc_name = "cmpu";
        8'h1B:   ipc_name = "mulu";
        8'h1C:   ipc_name = "divu";
        8'h1D:   ipc_name = "remu";
        8'h1E:   ipc_name = "sra";
        8'h1F:   ipc_name = "nor";     // asm 里的 not 展开成这条
        8'h20:   ipc_name = "jalr";
        8'h21:   ipc_name = "beq";
        8'h22:   ipc_name = "bneq";
        8'h23:   ipc_name = "bgt";
        8'h24:   ipc_name = "blt";
        8'h25:   ipc_name = "bge";
        8'h26:   ipc_name = "ble";
        8'h2F:   ipc_name = "jal";
        8'h31:   ipc_name = "lw";      // 访存：拍数不固定，仅供参考
        8'h32:   ipc_name = "lb";
        8'h41:   ipc_name = "sw";
        8'h42:   ipc_name = "sb";
        8'h50:   ipc_name = "iret";
        default: ipc_name = "?";
      endcase
   endfunction

   initial begin
      for (ipc_i = 0; ipc_i < 256; ipc_i = ipc_i + 1) begin
         ipc_cyc[ipc_i] = 0;
         ipc_cnt[ipc_i] = 0;
      end
   end

   always @(posedge clk) begin
      if (!rst) begin
         cyc_cnt = cyc_cnt + 1;
         if (ipc_en) begin
            // 取指公操作占 mpc 0..1（2026-11 取指预取后是 2 个字：
            // 等缓冲+写 IR / pc+=4），其余都算指令体
            if (soc.cu.mc.mpc <= 12'd1) if_cyc = if_cyc + 1;
            else                        body_cyc = body_cyc + 1;
         end
         if (ipc_en && ifetch_bnd) begin
            if (prev_cyc >= 0) begin
               ipc_k = ipc_key(prev_instr);
               ipc_d = cyc_cnt - prev_cyc;
               ipc_cyc[ipc_k] = ipc_cyc[ipc_k] + ipc_d;
               ipc_cnt[ipc_k] = ipc_cnt[ipc_k] + 1;
               ipc_tot_cyc = ipc_tot_cyc + ipc_d;
               ipc_tot_cnt = ipc_tot_cnt + 1;
               if (ipc_trace)
                  $display("    [ipc] #%0d @0x%08X %-6s word=0x%08X %0d 拍",
                           ipc_tot_cnt - 1, prev_pc - 4,
                           ipc_name(ipc_k), prev_instr, ipc_d);
            end
            prev_instr = soc.cu.id.instruct;
            prev_pc    = soc.cu.pc.pointing;
            prev_cyc   = cyc_cnt;
         end
      end
   end

   // ---- 期望值（必须与 test_ir.asm 一致）----
   initial begin
      names[0]="shli";  names[1]="srai";  names[2]="subi";  names[3]="muliu";
      names[4]="diviu"; names[5]="remiu"; names[6]="add";   names[7]="cmp";
      names[8]="and";   names[9]="or";    names[10]="shl";  names[11]="sra";
      names[12]="sub";  names[13]="xor";  names[14]="cmpu"; names[15]="mulu";
      names[16]="divu"; names[17]="remu"; names[18]="not";

      expected[0]  = 32'd40;          // shli  r1<<2
      expected[1]  = 32'd2;           // srai  r1>>>2
      expected[2]  = 32'd6;           // subi  r1-4
      expected[3]  = 32'd30;          // muliu r1*3
      expected[4]  = 32'd3;           // diviu r1/3
      expected[5]  = 32'd1;           // remiu r1%3
      expected[6]  = 32'd13;          // add   r1+r2
      expected[7]  = 32'd1;           // cmp   10 > 3 -> 1
      expected[8]  = 32'd2;           // and   r1&r2
      expected[9]  = 32'd11;          // or    r1|r2
      expected[10] = 32'd80;          // shl   r1<<r2
      expected[11] = 32'd1;           // sra   r1>>>r2
      expected[12] = 32'd7;           // sub   r1-r2
      expected[13] = 32'd9;           // xor   r1^r2
      expected[14] = 32'hFFFFFFFF;    // cmpu  3 < 10 (unsigned)
      expected[15] = 32'd30;          // mulu  r1*r2
      expected[16] = 32'd3;           // divu  r1/r2
      expected[17] = 32'd1;           // remu  r1%r2
      expected[18] = 32'hFFFFFFF5;    // not   ~r1
   end

   // ---- 波形导出（只导关键信号；不含 64KB SRAM / 微码 BRAM）----
   initial begin
      if (!$value$plusargs("vcd=%s", vcdpath))
        vcdpath = "autotest.vcd";
      $dumpfile(vcdpath);
      $dumpvars(0,
         autotest_tb.clk, autotest_tb.rst,
         // 取指 / 微码控制
         autotest_tb.soc.cu.pc_pointing,
         autotest_tb.soc.cu.mc_mpc,
         autotest_tb.soc.cu.mc_opcode,
         autotest_tb.soc.cu.mc_ctrl_signal,
         // IR / 译码
         autotest_tb.soc.cu.ir_instruct_out,
         autotest_tb.soc.cu.id_opcode,
         // ALU
         autotest_tb.soc.cu.alu_operate,
         autotest_tb.soc.cu.alu_done,
         autotest_tb.soc.cu.alu_res_comb,
         autotest_tb.soc.cu.au.result,
         // 寄存器堆写口
         autotest_tb.soc.cu.rf.we,
         autotest_tb.soc.cu.rf.wa,
         autotest_tb.soc.cu.rf.wd);
   end

   // ---- 预装程序：清零整块 RAM，再读入 hex ----
   initial begin
      if (!$value$plusargs("hex=%s", hexpath))
        hexpath = "test_ir.hex";
      #1;
      // block0 只有 16K = 4096 字（doc/dma-design.md §3），清零只需覆盖块0；
      // data1-4 各自 wide_ram 的 `ifdef sim` 清零负责。
      for (k = 0; k < 4096; k = k + 1)
        soc.mem.ram.mem[k] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);
      #100;
      rst = 0;
   end

   // ---- 主流程 ----
   initial begin
      npass = 0;
      nfail = 0;
      cyc   = 0;
      ipc_en    = 0;
      ipc_trace = $test$plusargs("ipc_trace");

      $display("=== autotest: I/R 指令微码回归 (19 条, 只读寄存器堆) ===");
      $display("    镜像 %0s", hexpath);

      wait (rst == 0);
      ipc_en = 1;                    // 复位释放后开始记拍

      // ---- Phase A：等 r15 == 0xAA，抓 r3..r14 ----
      while ((soc.cu.rf.u_ram.mem[15] !== MARK_A) && (cyc < MAXC)) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      if (cyc >= MAXC) begin
         $display("  (Phase A 未在 %0d 拍内出现 marker 0xAA)", MAXC);
         $display("AUTOTEST SUMMARY: 0/%0d PASS, %0d FAIL", N, N);
         $display("AUTOTEST RESULT: FAIL (timeout waiting marker A)");
         $finish;
      end
      for (i = 0; i < NPHA; i = i + 1)
        got[i] = soc.cu.rf.u_ram.mem[3 + i];
      $display("    marker A (r15=0x%08X) 出现在第 %0d 拍", soc.cu.rf.u_ram.mem[15], cyc);

      // ---- Phase B：等 r15 == 0xBB，抓 r3..r9 ----
      while ((soc.cu.rf.u_ram.mem[15] !== MARK_B) && (cyc < MAXC)) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      if (cyc >= MAXC) begin
         $display("  (Phase B 未在 %0d 拍内出现 marker 0xBB)", MAXC);
         $display("AUTOTEST SUMMARY: 0/%0d PASS, %0d FAIL", N, N);
         $display("AUTOTEST RESULT: FAIL (timeout waiting marker B)");
         $finish;
      end
      for (i = 0; i < N - NPHA; i = i + 1)
        got[NPHA + i] = soc.cu.rf.u_ram.mem[3 + i];
      $display("    marker B (r15=0x%08X) 出现在第 %0d 拍", soc.cu.rf.u_ram.mem[15], cyc);

      // ---- 比对 ----
      for (i = 0; i < N; i = i + 1) begin
         rn = (i < NPHA) ? (3 + i) : (3 + (i - NPHA));
         if (got[i] === expected[i]) begin
            npass = npass + 1;
            $display("  PASS  %-6s r%0d got=0x%08X", names[i], rn, got[i]);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-6s r%0d got=0x%08X exp=0x%08X",
                     names[i], rn, got[i], expected[i]);
         end
      end

      $display("AUTOTEST SUMMARY: %0d/%0d PASS, %0d FAIL", npass, N, nfail);
      if (nfail == 0)
        $display("AUTOTEST RESULT: PASS");
      else
        $display("AUTOTEST RESULT: FAIL (%0d/%0d 条不符)", nfail, N);

      // ---- IPC 统计输出 ----
      //   拍到 marker B 为止；之后程序跑进全 0 区（等价 nop）不参与统计。
      //   平均 IPC = 指令条数 / 这些指令总共占用的拍数。
      ipc_en = 0;
      $display("");
      $display("=== IPC 统计（每指令类型；lw/sw 等访存指令拍数不固定，未纳入）===");
      $display("  指令     次数    总拍数   平均CPI      IPC");
      for (ipc_i = 0; ipc_i < 256; ipc_i = ipc_i + 1) begin
         if (ipc_cnt[ipc_i] > 0) begin
            ipc_cpi = ipc_cyc[ipc_i] * 1.0 / ipc_cnt[ipc_i];
            ipc_val = ipc_cnt[ipc_i] * 1.0 / ipc_cyc[ipc_i];
            $display("  %-6s  %5d  %8d   %8.2f  %7.3f",
                     ipc_name(ipc_i[7:0]), ipc_cnt[ipc_i], ipc_cyc[ipc_i],
                     ipc_cpi, ipc_val);
         end
      end
      $display("  ---------------------------------------------------------");
      if (ipc_tot_cnt > 0) begin
         ipc_cpi = ipc_tot_cyc * 1.0 / ipc_tot_cnt;
         ipc_val = ipc_tot_cnt * 1.0 / ipc_tot_cyc;
         $display("  合计：%0d 条指令 / %0d 拍 → 平均 CPI %.2f，平均 IPC %.3f",
                  ipc_tot_cnt, ipc_tot_cyc, ipc_cpi, ipc_val);
      end
      // 注意：这里不写死任何"XX 拍"的数字 —— 换内存实现后它们就过期了。
      // 想看在位数字，直接看上面的表；这段只解释"为什么长这样"。
      $display("  注1：每条的拍数都含它自己的取指。");
      if (if_cyc + body_cyc > 0) begin
         ipc_cpi = if_cyc * 100.0 / (if_cyc + body_cyc);
         $display("       实测分解：取指公操作 %0d 拍 / 指令体 %0d 拍（取指占 %.1f%%）",
                  if_cyc, body_cyc, ipc_cpi);
      end
      $display("  注2：muliu/diviu 是移位加/减法的满程代价；mulu/divu/remu/remiu 在");
      $display("       test_ir.asm 里复用了同一组操作数(10,3)，命中 mul32/div32 的操作数");
      $display("       缓存，所以只花快路径的拍数 —— 不是满程。要测满程需换操作数。");

      $finish;
   end

endmodule
