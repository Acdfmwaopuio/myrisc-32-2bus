//=============================================================================
// auipc_tb.v -- 【auipc 取的是本条指令的地址】（配合 auipc.asm）
//
// 被测对象：09-auipc 的微码里那个 `abus_sel_past_pc`。
//
//   期望 rd = **本条 auipc 的地址** + (uimm20 << 12)
//   常见错误写成 bus 4 (`abus_sel_pc` = pc_pointing = 下一条取指地址)，
//   那样每条都偏 4 字节。2F-jal 里两者的分工是这个区分的最好判据：
//       返回地址用 abus_sel_pc，PC 相对目标用 abus_sel_past_pc
//
// 为什么读内存而不是直接读寄存器堆：
//   走 `sw` 落地，等于把"ALU 算出 -> 写回 rd -> 存进内存"整条路都验了。
//   直接掏 soc.cu.rf.u_ram.mem[5] 只能证明寄存器写对了，证明不了写口选择对。
//
// 判据（与 auipc.asm 的注释一一对应）：
//   check1 addr-of-auipc   mem[0x100] == 0x00000040  （用错 bus 4 会得 0x44）
//   check2 neighbour       mem[0x104] == 0x00000044  （相邻两条恰好差 4）
//   check3 negative-imm    mem[0x108] == 0xFFFFF048  （0x48 - 4096，零扩展回绕）
//   check4 pcrel-forward   mem[0x10C] == 0x00000800  （auipc+addi 一对取 @target）
//   check5 pcrel-backward  mem[0x110] == 0x00000058  （同一对往回取 @symref，负位移）
//
// 说明：check 的 note 一律 ASCII —— `$display("%0s", <宽 reg>)` 打印多字节
//   UTF-8 汉字会被截断成乱码，本仓库其它 tb 也踩过，这里不跟。
//
// 输出：
//   每条: "  PASS/FAIL  <name>  <说明>"
//   汇总: "AUIPC SUMMARY: <pass>/3 PASS, <fail> FAIL"
//   结论: "AUIPC RESULT: PASS" / "AUIPC RESULT: FAIL (...)"
//   run_auipc.sh 以退出码 0/1 反映结论。
//=============================================================================
`timescale 1ns/1ps

module auipc_tb;

   localparam integer N      = 5;
   localparam integer MAXC   = 3000;
   localparam [31:0]  FIN_PC = 32'h00000070;   // auipc.asm 的 fin: beq r0,r0,@fin
   localparam [31:0]  EXP_A  = 32'h00000040;   // 第一条 auipc 的地址
   localparam [31:0]  EXP_B  = 32'h00000044;
   localparam [31:0]  EXP_C  = 32'hFFFFF048;   // 0x48 - 4096
   localparam [31:0]  EXP_D  = 32'h00000800;   // auipc+addi 取 @target（正位移）
   localparam [31:0]  EXP_E  = 32'h00000058;   // auipc+addi 取 @symref（负位移）

   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   myrisc32_soc soc(.clk(clk), .rst(rst), .exti(5'b00000));

   reg [8*256-1:0] hexpath;
   reg [8*256-1:0] vcdpath;
   integer         i, cyc, npass, nfail, timed_out;

   reg [31:0]      wa, wb, wc, wd, we;

   // 宽 RAM 是字数组（soc.mem.ram.mem[字地址]），这里按字节读（小端）
   function [7:0] ramb;
      input [31:0] a;
      ramb = soc.mem.ram.mem[a[15:2]] >> (8*a[1:0]);
   endfunction

   function [31:0] memw;
      input [15:0] a;
      begin
         memw = {ramb(a+3), ramb(a+2), ramb(a+1), ramb(a)};
      end
   endfunction

   task chk;
      input [8*16-1:0] nm;
      input            ok;
      input [8*80-1:0] note;
      begin
         if (ok) begin
            npass = npass + 1;
            $display("  PASS  %-16s %0s", nm, note);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-16s %0s", nm, note);
         end
      end
   endtask

   // ---- 波形导出（只导关键信号）----
   initial begin
      if (!$value$plusargs("vcd=%s", vcdpath))
        vcdpath = "auipc.vcd";
      $dumpfile(vcdpath);
      $dumpvars(0,
         auipc_tb.clk, auipc_tb.rst,
         auipc_tb.soc.cu.pc_pointing,
         auipc_tb.soc.cu.past_pc,
         auipc_tb.soc.cu.mc_mpc,
         auipc_tb.soc.cu.mc_opcode,
         auipc_tb.soc.cu.mc_ctrl_signal,
         auipc_tb.soc.cu.alu_res);
   end

   // ---- 预装程序：清零整块 RAM，再读入 hex ----
   initial begin
      if (!$value$plusargs("hex=%s", hexpath))
        hexpath = "auipc.hex";
      #1;
      // block0 只有 16K = 4096 字（doc/dma-design.md §3）
      for (i = 0; i < 4096; i = i + 1)
        soc.mem.ram.mem[i] = 32'h0;
      $readmemh(hexpath, soc.mem.ram.mem);
      #100;
      rst = 0;
   end

   // ---- 主流程 ----
   initial begin
      npass = 0; nfail = 0; cyc = 0;
      timed_out = 0;

      $display("=== auipc：rd = 本条指令地址 + (imm20<<12) ===");
      $display("    镜像 %0s", hexpath);

      wait (rst == 0);

      // 跑到 fin 自循环为止
      while (soc.cu.pc_pointing !== FIN_PC && cyc < MAXC) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      timed_out = (soc.cu.pc_pointing !== FIN_PC);

      // 三个见证字是紧挨着 fin 之前写的；多给几拍让最后一笔落稳
      repeat (40) @(posedge clk);

      wa = memw(16'h0100);
      wb = memw(16'h0104);
      wc = memw(16'h0108);
      wd = memw(16'h010C);
      we = memw(16'h0110);

      $display("    cyc~%0d", cyc);
      $display("    mem[0x100]=0x%08X  mem[0x104]=0x%08X  mem[0x108]=0x%08X",
               wa, wb, wc);
      $display("    mem[0x10C]=0x%08X  mem[0x110]=0x%08X", wd, we);

      chk("addr-of-auipc",
          (wa === EXP_A),
          (wa === EXP_A)
             ? "mem[0x100] == 0x40: rd = address of the auipc itself"
             : "mem[0x100] != 0x40 (0x44 means bus 4 pc_pointing was used = next PC)");

      chk("neighbour",
          (wb === EXP_B),
          (wb === EXP_B)
             ? "mem[0x104] == 0x44: consecutive auipc differ by exactly 4"
             : "mem[0x104] != 0x44: addresses are not 4 apart");

      chk("negative-imm",
          (wc === EXP_C),
          (wc === EXP_C)
             ? "mem[0x108] == 0xFFFFF048: imm is zero-extended, 0x48-4096 wraps"
             : "mem[0x108] != 0xFFFFF048: immediate not zero-extended / no wrap");

      chk("pcrel-forward",
          (wd === EXP_D),
          (wd === EXP_D)
             ? "mem[0x10C] == 0x800: auipc+addi pair resolved @target (+0x7A8)"
             : "mem[0x10C] != 0x800: PC-relative pair resolved the wrong address");

      chk("pcrel-backward",
          (we === EXP_E),
          (we === EXP_E)
             ? "mem[0x110] == 0x58: same pair pointing backwards (D = -12)"
             : "mem[0x110] != 0x58: negative PC-relative delta is wrong");

      $display("AUIPC SUMMARY: %0d/%0d PASS, %0d FAIL", npass, N, nfail);
      if (nfail == 0)
        $display("AUIPC RESULT: PASS");
      else if (timed_out)
        $display("AUIPC RESULT: FAIL (%0d/%0d mismatched, and never reached fin)", nfail, N);
      else
        $display("AUIPC RESULT: FAIL (%0d/%0d mismatched)", nfail, N);
      $finish;
   end

endmodule
