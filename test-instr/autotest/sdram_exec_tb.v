//=============================================================================
// sdram_exec_tb.v -- "程序住在 block0" vs "程序住在 SDRAM" 的吞吐量对拍
//
// 用法：bash run_sdram_exec.sh（汇编 + 编译 + 跑两种放置 + 出表）。别单独跑 vvp。
//
// 测的是什么
// ----------
//   同一份二进制（sdram_exec.asm，位置无关）放两个地方各跑一遍：
//     case=bram   : 镜像铺在 block0（0x0 起，片内 RAM），数据还是访问 SDRAM 窗口
//     case=sdram  : block0 只放两条指令的跳板（sdram_exec_stub.asm），镜像放进
//                   **颗粒模型的阵列**里（= 0x0080_0000 起），取指从此走
//                   北桥设备 11 → 窗口层 → 字级层 → 控制器 → 颗粒
//   拍数由程序里的自由运行定时器给出（见 sdram_exec.asm 头部说明）。
//
// 期望值不来自被测对象
// --------------------
//   * 结果块里的 t0/t1 只是"定时器读数"，吞吐量由 tb 除出来；
//   * 完成信号是内存里的 0xDEADBEEF 哨兵（0x2030），不是寄存器值；
//   * 颗粒阵列里 code 区（前 256 字）在跑完后要和镜像**逐字相同** ——
//     证明 SDRAM 版没有把自己的代码踩掉（写循环刻意从 +0x1000 起）；
//   * 数据区（0x1000 起的 256 字）直接查颗粒阵列，必须全是 0x1234。
//
// 时钟
// ----
//   27.0MHz（37.04ns），与真实板一致：颗粒模型的上电 200us 是**按真实时间**判的，
//   控制器的上电计数是**按拍数**算的，只有在这个频率下两者才对得上。
//
// 输出
// ----
//   "METRIC <case> <name> <value>"  每行一个指标（run_sdram_exec.sh 抽出来做表）
//   "EXEC RESULT: PASS/FAIL"
//=============================================================================
`timescale 1ns/1ps

module sdram_exec_tb;

   localparam integer NRAMW    = 4096;      // block0 字数（16K / 4）
   localparam integer NIMG     = 256;       // 装进 SDRAM 的镜像字数上限（1KB）
   localparam integer MAXC     = 1000000;   // 拍上限（37.04ns/拍 ≈ 37ms）
   localparam [31:0]  DONEFLAG = 32'hDEADBEEF;    // 完成哨兵（见 sdram_exec.asm [5]）
   localparam [31:0]  RESBASE  = 32'h00002000;   // 结果块基址（见 sdram_exec.asm）
   localparam [31:0]  ALU_N    = 32'd14000;      // ALU 循环指令数 = 14 x 1000
   localparam [31:0]  MEM_N    = 32'd256;        // 写/读循环字数
   localparam [31:0]  MEM_INSN = 32'd1024;       // 写/读循环指令数 = 4 x 256

   reg clk = 0;
   reg rst = 1;
   always #18.52 clk = ~clk;                // 27.0MHz

   // ---- 片内 SDRAM 的颗粒脚 ----
   wire [31:0] IO_sdram_dq;
   wire [10:0] O_sdram_addr;
   wire [1:0]  O_sdram_ba;
   wire        O_sdram_clk, O_sdram_cke, O_sdram_cs_n, O_sdram_cas_n,
               O_sdram_ras_n, O_sdram_wen_n;
   wire [3:0]  O_sdram_dqm;

   myrisc32_soc soc(
      .clk(clk), .rst(rst),
      .O_sdram_clk(O_sdram_clk),     .O_sdram_cke(O_sdram_cke),
      .O_sdram_cs_n(O_sdram_cs_n),   .O_sdram_cas_n(O_sdram_cas_n),
      .O_sdram_ras_n(O_sdram_ras_n), .O_sdram_wen_n(O_sdram_wen_n),
      .IO_sdram_dq(IO_sdram_dq),     .O_sdram_addr(O_sdram_addr),
      .O_sdram_ba(O_sdram_ba),       .O_sdram_dqm(O_sdram_dqm));

   sdr_model #(.T_POWERUP_NS(200000), .T_REFI_NS(15625)) u_sdr(
      .SDRAM_CLK(O_sdram_clk), .SDRAM_CKE(O_sdram_cke), .SDRAM_nCS(O_sdram_cs_n),
      .SDRAM_nRAS(O_sdram_ras_n), .SDRAM_nCAS(O_sdram_cas_n), .SDRAM_nWE(O_sdram_wen_n),
      .SDRAM_A(O_sdram_addr), .SDRAM_BA(O_sdram_ba), .SDRAM_DQM(O_sdram_dqm),
      .SDRAM_DQ(IO_sdram_dq));

   reg [8*256-1:0] hexpath, stubpath, vcdpath, casename;
   reg [31:0] img [0:NIMG-1];
   reg [22:0] sa;
   integer k, cyc, badimg, baddat;
   reg [31:0] t0, t1, d_alu, d_wr, d_rd, st;

   function [31:0] ramw;                    // 读 block0
      input [31:0] a;
      ramw = soc.mem.ram.mem[a[13:2]];
   endfunction

   function [31:0] res;                     // 读结果块第 n 个字
      input integer n;
      res = ramw(RESBASE + 4*n);
   endfunction

   function [31:0] sdrw;                    // 读颗粒阵列（线性字节地址 a）
      input [22:0] a;
      sdrw = u_sdr.mem[a[22:21]][a[20:10]][a[9:2]];
   endfunction

   // ---- 波形（只导关键信号，别把 8MB 阵列导进去）----
   initial begin
      if (!$value$plusargs("vcd=%s", vcdpath)) vcdpath = "sdram_exec.vcd";
      $dumpfile(vcdpath);
      $dumpvars(0,
         sdram_exec_tb.clk, sdram_exec_tb.rst,
         sdram_exec_tb.soc.cu.pc_pointing,
         sdram_exec_tb.soc.cu.req_valid, sdram_exec_tb.soc.cu.req_we,
         sdram_exec_tb.soc.cu.req_addr, sdram_exec_tb.soc.cu.req_ready,
         sdram_exec_tb.soc.cu.req_done,
         sdram_exec_tb.soc.sd_valid, sdram_exec_tb.soc.sd_ready,
         sdram_exec_tb.soc.sd_done, sdram_exec_tb.soc.sd_addr);
   end

   // ---- 预装：block0 清零 -> 铺镜像（或跳板）；SDRAM 版再把镜像写进颗粒阵列 ----
   initial begin
      if (!$value$plusargs("hex=%s",  hexpath))  hexpath  = "sdram_exec.hex";
      if (!$value$plusargs("stub=%s", stubpath)) stubpath = "sdram_exec_stub.hex";
      if (!$value$plusargs("case=%s", casename)) casename = "bram";
      #1;
      for (k = 0; k < NRAMW; k = k + 1)
        soc.mem.ram.mem[k] = 32'h0;
      for (k = 0; k < NIMG; k = k + 1)
        img[k] = 32'h0;
      $readmemh(hexpath, img);                       // 镜像（同一份，两种 case 都用）

      if (casename == "sdram") begin
         $readmemh(stubpath, soc.mem.ram.mem);       // block0 = 两条指令的跳板
         sa = 23'h0;
         for (k = 0; k < NIMG; k = k + 1) begin
            u_sdr.mem[sa[22:21]][sa[20:10]][sa[9:2]] = img[k];
            sa = sa + 23'd4;
         end
      end else begin
         $readmemh(hexpath, soc.mem.ram.mem);        // block0 = 镜像本身
      end
      #100;
      rst = 0;
   end

   // ---- 主流程 ----
   initial begin
      cyc = 0;
      $display("=== sdram_exec: 程序住 block0 vs 住 SDRAM（27.0MHz，镜像 %0s）===", hexpath);
      $display("    case=%0s", casename);

      wait (rst == 0);
      // 盯**内存**里的 done 哨兵，不盯寄存器：r15 是 ALU 循环的累加器，
      // 它会一拍拍路过 0xAA（=170），盯寄存器会在第 170 轮就以为跑完了。
      while ((ramw(32'h2030) !== DONEFLAG) && (cyc < MAXC)) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      if (cyc >= MAXC) begin
         $display("  (未在 %0d 拍内出现 done 哨兵 0xDEADBEEF)", MAXC);
         $display("EXEC RESULT: FAIL (timeout waiting marker)");
         $finish;
      end
      $display("    done 哨兵出现在第 %0d 拍（含 SDRAM 上电 200us ≈ 5415 拍）", cyc);

      t0 = res(0); t1 = res(1); d_alu = t0 - t1;
      t0 = res(3); t1 = res(4); d_wr  = t0 - t1;
      t0 = res(6); t1 = res(7); d_rd  = t0 - t1;
      st = res(11);

      $display("  -- 结果块 --");
      $display("    ALU 指令数=%0d  写字数=%0d  读字数=%0d  STATUS=0x%08X (init_done=%0d)",
               res(2), res(5), res(8), st, st[1]);

      // 独立裁判（1）：颗粒阵列里前 256 字必须和镜像逐字相同
      //   只在 sdram case 有意义 —— bram case 里程序根本没进 SDRAM，
      //   颗粒阵列前 1KB 是未初始化（X），拿它比只会得到 256 个"不符"。
      badimg = 0;
      if (casename == "sdram") begin
         sa = 23'h0;
         for (k = 0; k < NIMG; k = k + 1) begin
            if (sdrw(sa) !== img[k]) badimg = badimg + 1;
            sa = sa + 23'd4;
         end
         $display("    颗粒阵列 code 区 与镜像不符的字数 = %0d （期望 0）", badimg);
      end else begin
         $display("    颗粒阵列 code 区：bram case 不检查（程序没进 SDRAM）");
      end
      // 独立裁判（2）：数据区 0x1000 起 256 字必须全是 0x1234
      baddat = 0;
      sa = 23'h1000;
      for (k = 0; k < 256; k = k + 1) begin
         if (sdrw(sa) !== 32'h0000_1234) baddat = baddat + 1;
         sa = sa + 23'd4;
      end
      $display("  -- 独立裁判 --");
      $display("    颗粒阵列 data 区 不是 0x1234 的字数 = %0d （期望 0）", baddat);
      $display("    程序自己读回的两个字：写完=%0x 读完=%0x（期望都是 0x00001234）",
               res(9), res(10));
      $display("    (颗粒侧统计: ACT=%0d READ=%0d WRITE=%0d REFRESH=%0d, 模型错误=%0d)",
               u_sdr.n_act, u_sdr.n_read, u_sdr.n_write, u_sdr.n_refresh, u_sdr.errors);

      $display("  -- 吞吐量 --");
      $display("    ALU  循环 %0d 条指令 / %0d 拍 = %0.3f 拍/指令 = %0.2f MIPS",
               ALU_N, d_alu, d_alu*1.0/ALU_N, 27.0/(d_alu*1.0/ALU_N));
      $display("    写   循环 %0d 字 / %0d 拍 = %0.3f 拍/字 = %0.3f 拍/指令 = %0.2f MB/s",
               MEM_N, d_wr, d_wr*1.0/MEM_N, d_wr*1.0/MEM_INSN, 27648.0/d_wr);
      $display("    读   循环 %0d 字 / %0d 拍 = %0.3f 拍/字 = %0.3f 拍/指令 = %0.2f MB/s",
               MEM_N, d_rd, d_rd*1.0/MEM_N, d_rd*1.0/MEM_INSN, 27648.0/d_rd);

      $display("METRIC %0s cyc_total %0d", casename, cyc);
      $display("METRIC %0s cyc_per_instr %0.4f", casename, d_alu*1.0/ALU_N);
      $display("METRIC %0s mips %0.4f", casename, 27.0/(d_alu*1.0/ALU_N));
      $display("METRIC %0s wr_cyc_per_word %0.4f", casename, d_wr*1.0/MEM_N);
      $display("METRIC %0s wr_cyc_per_instr %0.4f", casename, d_wr*1.0/MEM_INSN);
      $display("METRIC %0s wr_mbps %0.4f", casename, 27648.0/d_wr);
      $display("METRIC %0s rd_cyc_per_word %0.4f", casename, d_rd*1.0/MEM_N);
      $display("METRIC %0s rd_cyc_per_instr %0.4f", casename, d_rd*1.0/MEM_INSN);
      $display("METRIC %0s rd_mbps %0.4f", casename, 27648.0/d_rd);
      $display("METRIC %0s sdram_read_cmds %0d", casename, u_sdr.n_read);
      $display("METRIC %0s sdram_write_cmds %0d", casename, u_sdr.n_write);

      if ((badimg == 0) && (baddat == 0) && (u_sdr.errors == 0) &&
          (res(9) === 32'h0000_1234) && (res(10) === 32'h0000_1234) && (st[1] === 1'b1))
        $display("EXEC RESULT: PASS");
      else
        $display("EXEC RESULT: FAIL (badimg=%0d baddat=%0d errors=%0d)",
                 badimg, baddat, u_sdr.errors);
      $finish;
   end

endmodule
