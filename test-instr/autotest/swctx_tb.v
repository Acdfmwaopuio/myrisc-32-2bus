//=============================================================================
// swctx_tb.v -- swctx（切寄存器组）功能回归
//
// 判据只有两条，都不看总线、不看控制字：
//
//   1. 直接读寄存器堆本体 `soc.cu.rf.u_ram.mem[组号*16 + 寄存器号]`。
//      只有 ctx 真的接进了 BSRAM 的两个读地址和写地址的高位，那些值才可能
//      同时成立 —— 任何"切了个寂寞"的实现都会在这里露馅。
//
//   2. 记录 `soc.cu.ctx_r` 每一次实际变化，和期望的跳转序列比对：
//          0 -> 1 -> 3 -> 31 -> 0
//      `swctx r1, -2` 和 `swctx r1, 30` 算出来都是 3（留在本组），所以**不**
//      出现在序列里 —— 它们靠"组 3 的 r4/r5 被写对"来判定。
//
// 采样点用 negedge：ctx_r 在 posedge 更新，negedge 采到的已经是新值，
// 不跟 DUT 的 always 块抢同一个沿。
//
// 运行：bash test-instr/autotest/run_swctx.sh
//=============================================================================
`timescale 1ns/1ps

module swctx_tb;

   localparam [31:0]  MARK  = 32'h000000AA;   // 组 0 的 r15 上的结束标记
   localparam integer MAXC  = 20000;          // 超时周期数
   localparam integer NCHK  = 22;             // 检查项数
   localparam integer NTR   = 4;              // 期望的 ctx 变化次数

   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   myrisc32_soc soc(.clk(clk), .rst(rst));

   reg [8*256-1:0] hexpath;

   // ---- ctx 变化轨迹 ----
   reg [4:0] ctx_seen = 5'd0;
   reg [4:0] trace    [0:63];
   integer   ntrace   = 0;
   always @(negedge clk)
     if (soc.cu.ctx_r !== ctx_seen) begin
        if (ntrace < 64) trace[ntrace] = soc.cu.ctx_r;
        ntrace = ntrace + 1;
        ctx_seen = soc.cu.ctx_r;
     end

   // ---- 期望表：(组号, 寄存器号, 期望值, 说明) ----
   //   说明里写清"这一项要抓的是哪个 bug"，失败时一眼能看出来。
   integer         e_ctx [0:NCHK-1];
   integer         e_reg [0:NCHK-1];
   reg [31:0]      e_val [0:NCHK-1];
   reg [8*32-1:0]  e_nam [0:NCHK-1];

   integer i, cyc, npass, nfail;
   reg [31:0] got;

   initial begin
      // ⚠ 名字用纯 ASCII：iverilog 的 %s 打印超过 64 位的宽向量时，多字节
      //   字符会按字节被截成乱码（e_nam 是 8*32 位）。注释里仍可写中文。
      e_ctx[ 0]= 0; e_reg[ 0]= 2; e_val[ 0]=32'h0000_0102; e_nam[ 0]="ctx0 seed r2";
      e_ctx[ 1]= 0; e_reg[ 1]= 3; e_val[ 1]=32'h0000_0103; e_nam[ 1]="ctx0 seed r3";
      e_ctx[ 2]= 0; e_reg[ 2]= 4; e_val[ 2]=32'h0000_0104; e_nam[ 2]="ctx0 seed r4";
      e_ctx[ 3]= 0; e_reg[ 3]= 5; e_val[ 3]=32'h0000_0105; e_nam[ 3]="ctx0 seed r5";
      e_ctx[ 4]= 1; e_reg[ 4]= 2; e_val[ 4]=32'h0000_1102; e_nam[ 4]="ctx1 r2";
      e_ctx[ 5]= 1; e_reg[ 5]= 3; e_val[ 5]=32'h0000_1103; e_nam[ 5]="ctx1 r3";
      e_ctx[ 6]= 1; e_reg[ 6]= 4; e_val[ 6]=32'h0000_1104; e_nam[ 6]="ctx1 r4";
      e_ctx[ 7]= 1; e_reg[ 7]= 5; e_val[ 7]=32'h0000_1105; e_nam[ 7]="ctx1 r5";
      e_ctx[ 8]= 3; e_reg[ 8]= 2; e_val[ 8]=32'h0000_3302; e_nam[ 8]="ctx3 r2";
      e_ctx[ 9]= 3; e_reg[ 9]= 3; e_val[ 9]=32'h0000_3303; e_nam[ 9]="ctx3 r3";
      e_ctx[10]= 3; e_reg[10]= 7; e_val[10]=32'h0000_0030; e_nam[10]="ctx3 r7";
      e_ctx[11]= 3; e_reg[11]= 8; e_val[11]=32'h0000_7777; e_nam[11]="ctx3 r8 (r0==0)";
      e_ctx[12]= 3; e_reg[12]= 9; e_val[12]=32'h0000_1234; e_nam[12]="ctx3 r9 (r0==0)";
      e_ctx[13]= 3; e_reg[13]= 4; e_val[13]=32'h0000_3344; e_nam[13]="ctx3 r4 signed simm";
      e_ctx[14]= 3; e_reg[14]= 5; e_val[14]=32'h0000_3355; e_nam[14]="ctx3 r5 5-bit mask";
      e_ctx[15]=31; e_reg[15]= 2; e_val[15]=32'h0000_1F02; e_nam[15]="ctx31 r2 wrap -1";
      e_ctx[16]= 3; e_reg[16]= 0; e_val[16]=32'h0000_0000; e_nam[16]="ctx3 r0 stays 0";
      e_ctx[17]=30; e_reg[17]= 4; e_val[17]=32'h0000_0000; e_nam[17]="ctx30 untouched";
      e_ctx[18]= 3; e_reg[18]= 6; e_val[18]=32'h0000_0000; e_nam[18]="ctx3 r6 untouched";
      e_ctx[19]= 1; e_reg[19]= 1; e_val[19]=32'h0000_0000; e_nam[19]="ctx1 r1 untouched";
      e_ctx[20]= 0; e_reg[20]= 6; e_val[20]=32'h0000_0000; e_nam[20]="ctx0 r6 untouched";
      e_ctx[21]= 0; e_reg[21]=15; e_val[21]=32'h0000_00AA; e_nam[21]="ctx0 r15 marker";

      if (!$value$plusargs("hex=%s", hexpath))
        hexpath = "test_swctx.hex";
   end

   // ---- 预装程序 ----
   integer k;
   initial begin
      #1;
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

      $display("=== swctx：寄存器组切换回归（直接读 BSRAM 本体）===");
      $display("    镜像 %0s", hexpath);

      wait (rst == 0);

      // 等 marker：组 0 的 r15 == 0xAA（ctx 全程只有组 0 会碰 r15）
      while ((soc.cu.rf.u_ram.mem[15] !== MARK) && (cyc < MAXC)) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      if (cyc >= MAXC) begin
         $display("SWCTX RESULT: FAIL (超时 %0d 拍仍未见到 marker)", MAXC);
         $finish;
      end
      $display("    marker 出现在第 %0d 拍", cyc);
      #1;

      // ---- ctx 变化轨迹 ----
      $write("    ctx 轨迹: 0");
      for (i = 0; i < ntrace; i = i + 1)
        $write(" -> %0d", trace[i]);
      $write("\n");
      if (ntrace != NTR) begin
         nfail = nfail + 1;
         $display("  FAIL  ctx 变化次数 got=%0d exp=%0d", ntrace, NTR);
      end else begin
         if (trace[0]==5'd1 && trace[1]==5'd3 && trace[2]==5'd31 && trace[3]==5'd0) begin
            npass = npass + 1;
            $display("  PASS  ctx 轨迹 0 -> 1 -> 3 -> 31 -> 0");
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  ctx 轨迹 got=%0d,%0d,%0d,%0d exp=1,3,31,0",
                     trace[0], trace[1], trace[2], trace[3]);
         end
      end

      // ---- 逐项比对寄存器堆 ----
      for (i = 0; i < NCHK; i = i + 1) begin
         got = soc.cu.rf.u_ram.mem[e_ctx[i]*16 + e_reg[i]];
         if (got === e_val[i]) begin
            npass = npass + 1;
            $display("  PASS  %-26s mem[%2d*16+%2d] = 0x%08X",
                     e_nam[i], e_ctx[i], e_reg[i], got);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-26s mem[%2d*16+%2d] = 0x%08X exp=0x%08X",
                     e_nam[i], e_ctx[i], e_reg[i], got, e_val[i]);
         end
      end

      $display("SWCTX SUMMARY: %0d/%0d PASS, %0d FAIL", npass, npass+nfail, nfail);
      if (nfail == 0)
        $display("SWCTX RESULT: PASS");
      else
        $display("SWCTX RESULT: FAIL (%0d 项不符)", nfail);
      $finish;
   end

endmodule
