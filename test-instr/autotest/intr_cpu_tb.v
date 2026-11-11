//=============================================================================
// intr_cpu_tb.v -- 【CPU 带中断测试】中断进入 + 中断返回(iret)（配合 intr_cpu.asm）
//                  跑整个 SoC + 微码，tb 主动驱动 exti 制造中断；
//                  重点是 CPU 侧：中断入口、iret_addr 返回地址、isr_running。
//                  （只测中断控制器本身的是另一套：intr_ctrl_tb.v + make intr_ctrl_tb）
//
// 用法：用同目录 run_intr_cpu.sh（汇编 + 编译 + 从仓库根运行），别单独跑 vvp。
//
// 与其它 tb 最大的不同：这里 tb 要**主动制造中断**。
//   exti[] 经 irq_map.v 直连中断线（一位一个源）：exti[0]=INT0=irq2、
//   exti[1]=INT1=irq3，所以：
//     * 见到 mem[0x3F0] == 1（主程序配好中断控制器、设好日志指针后写的握手字）
//       -> 拉高 exti[0]，制造第一次中断（irq2 -> ISR0 @0x280）
//     * 见到 mem[0x3F4] == 1（主程序跑完 9 组编号、写完日志结束符后写的）
//       -> 拉高 exti[1]，制造第二次中断（irq3 -> ISR1 @0x2B0）
//   用内存握手字而不是"猜 PC 数值"，程序一改布局 tb 也不用跟着改。
//
// 判据（核心是 iret 返回地址对不对）：
//   主程序做 9 组 "sw 编号到日志 / 指针 +4"，编号 1..9 预置在寄存器里；
//   ISR0 把 0xAA 写到固定地址 0x3FC，ISR1 把 0xBB 写到固定地址 0x3F8。
//   正确结果 = "日志有结束符 0x7FF，且恰好是 1,2,...,9，每个一次"。
//   组内两条指令（sw / addi）任何一条被跳过或重跑，都会让编号缺一个或重一个：
//       少编号 -> iret 返回 +4（中间那条被跳过）
//       多编号 -> iret 返回 -4（某条被重跑）
//       编号乱 -> 返回地址算错
//   另外还数"数据区写事务"条数（ret-wr-cnt）：sw 是幂等的（写同一个值到同
//   一个地址看不出区别），但**重跑一次就会在总线上多出一次写事务**，所以这条
//   判据专门兜住"iret 返回 -4 且被重跑的是 sw"这种情况。
//
// ⚠ ISR0 的 marker **不在日志里**（2026-10-05 修）：原先 ISR0 是继续用主程序的
//   r10 往日志里插 0xAA 的，那是个竞争 —— 一组是 `sw`/`addi` 两条，中断却可能
//   落在这一组的两条**之间**；此时 r10 还指着主程序刚写过的格子，ISR0 就把它
//   覆盖掉、再推进指针，于是主程序的编号永久丢失、日志里多出一个空洞。
//   （实测：主程序 0x58 的 `sw r1` 已把 1 写进 0x300，中断在随后的边界被接受、
//     iret_addr=0x5C 完全正确，但 ISR0 把 0x300 改成了 0xAA。）
//   现在 ISR0 写独立的 0x3FC，日志**只有主程序写**，不再有竞争。
//
// 工程上要提醒的一点：00-0-interrupted-ifetch 被 mcode_packer.py 排除在打包之外，
//   真正生效的是 mcode_ctrl_v2.v 里硬布线的 `ctrl_signal = 32'h00002003`。
//   所以中断进入阶段出问题时，先看那一句，而不是微码源文件。
//
// 输出：
//   每条: "  PASS/FAIL  <name>  <说明>"
//   汇总: "INTR_CPU SUMMARY: <pass>/7 PASS, <fail> FAIL"
//   结论: "INTR_CPU RESULT: PASS" / "INTR_CPU RESULT: FAIL (...)"
//   run_intr_cpu.sh 以退出码 0/1 反映结论。
//=============================================================================
`timescale 1ns/1ps

module intr_cpu_tb;

   localparam integer N        = 9;
   localparam [31:0]  MARK     = 32'h000000AA;
   localparam integer MAXC     = 20000;
   localparam [15:0]  LOG_BASE = 16'h0300;
   localparam integer LOGMAX   = 64;
   localparam [31:0]  LOG_END  = 32'h000007FF;   // intr_cpu.asm 写的日志结束符
   localparam [31:0]  ISR0_PC  = 32'h00000280;   // 配置给 irq2(exti[0]) 的入口
   localparam [31:0]  FLAG0    = 32'h000003F0;   // 握手字：请求第一次中断
   localparam [31:0]  FLAG1    = 32'h000003F4;   // 握手字：请求第二次中断
   localparam [31:0]  WIT0     = 32'h000003FC;   // ISR0 的独立证据字（不占日志）
   localparam [31:0]  WIT1     = 32'h000003F8;   // ISR1 的独立证据字
   localparam [31:0]  WIT_PC   = 32'h000003E4;   // ISR0 通过 MMIO 0x3E0 读到的"被中断的 PC"
   localparam [31:0]  WIT_REDIR= 32'h000003DC;   // "iret 被重定向"证据（landing 写 0xCC）
   localparam integer NID      = 9;              // 日志里的编号个数 1..NID
   // 数据区(0x300..0x3FF)期望的"写事务"条数。
   // ⚠ tb 只数**低位 RAM** 的被写（req_addr[31:8] == 0x000003）：ISR1 那条
   //   `sw 0x3E0(r11)` 走的是 MMIO（r11 = 0xFFFF_F000 → 0xFFFF_F3E0），
   //   **不算**在数据区里。所以这里比条目数少 1。
   //   NID 个编号 + 日志结束符 + flag0 + flag1
   //   + ISR0 证据字 + ISR0 读到的 iret_addr 备份 + ISR1 证据字
   //   + landing 的重定向证据字
   localparam integer EXP_WR   = NID + 7;

   reg clk = 0;
   reg rst = 1;
   always #5 clk = ~clk;

   // exti 由 tb 驱动；低 5 位直接进 intr_ctrl 的 irq_lines
   reg [4:0] exti = 5'b00000;

   myrisc32_soc soc(.clk(clk), .rst(rst), .exti(exti));

   reg [8*256-1:0] hexpath;
   reg [8*256-1:0] vcdpath;
   integer         i, j, k, cyc;
   integer         npass, nfail;
   integer         timed_out;
   reg             seen_isr_entry = 0;

   integer         nlog, term_at, have_aa, have_bb, nids, dup, order_ok;
   integer         nwr;                 // 数据区写事务计数（见 ret-wr-cnt）
   reg             wr_seen;
   reg [31:0]      pc_at_intr = 32'h0;  // 中断被接受那一拍的 PC（独立观测，给 iret-read 对拍）
   reg             pc_at_intr_seen = 0; // 只记第一次（ISR0 那次）
   reg [31:0]      v_pc, v_redir;       // iret-read / iret-redir 用的证据字
   reg [31:0]      logv [0:LOGMAX-1];
   reg [31:0]      ids  [0:LOGMAX-1];

   // 宽 RAM 是字数组（soc.mem.ram.mem[字地址]），这里按字节读（小端）
   function [7:0] ramb;
      input [31:0] a;
      ramb = soc.mem.ram.mem[a[15:2]] >> (8*a[1:0]);
   endfunction

   // 读 32 位小端字
   function [31:0] memw;
      input [15:0] a;
      begin
         memw = {ramb(a+3), ramb(a+2), ramb(a+1), ramb(a)};
      end
   endfunction

   // ---- tb 侧的"中断注入器" ----
   // 用内存握手字触发 exti；顺带记录 pc 是否真的到过配置的 ISR 入口。
   // 同时数"数据区写事务"：iret 返回到前一条时，那条若是 sw 就会多出一次写。
   always @(posedge clk) begin
      if (memw(FLAG0[15:0]) === 32'h00000001) exti[0] <= 1'b1;
      if (memw(FLAG1[15:0]) === 32'h00000001) exti[1] <= 1'b1;
      if (soc.cu.pc_pointing === ISR0_PC)      seen_isr_entry <= 1'b1;
      if (soc.cu.req_valid && soc.cu.req_we && (soc.cu.req_addr[31:8] === 24'h000003)) begin
         if (!wr_seen) nwr = nwr + 1;   // 一次 sw 只算一个上升沿
         wr_seen = 1'b1;
      end else
         wr_seen = 1'b0;

      // "被中断的 PC"的**独立观测**：走 CPU 的 PC 总线，不碰 iret_addr 寄存器。
      // 用来和 ISR0 通过 MMIO 0x3E0 读到的值对拍（iret-read），这样就不必
      // 把某个 PC 数值写死进 tb。只记第一次（ISR0 那次）；interrupt_pending
      // 是被接受那一拍的单周期脉冲，且它组合依赖的 isr_running 现在是非阻塞
      // 赋值，所以这一拍读 pc_pointing 没有同沿竞争。
      if (soc.cu.interrupt_pending && !pc_at_intr_seen) begin
         pc_at_intr      <= soc.cu.pc_pointing;
         pc_at_intr_seen <= 1'b1;
      end
   end

   task chk;
      input string nm;
      input        ok;
      input string note;
      begin
         if (ok) begin
            npass = npass + 1;
            $display("  PASS  %-12s %0s", nm, note);
         end else begin
            nfail = nfail + 1;
            $display("  FAIL  %-12s %0s", nm, note);
         end
      end
   endtask

   // ---- 波形导出（只导关键信号；不含 64KB SRAM / 微码 BRAM）----
   initial begin
      if (!$value$plusargs("vcd=%s", vcdpath))
        vcdpath = "intr_cpu.vcd";
      $dumpfile(vcdpath);
      $dumpvars(0,
         intr_cpu_tb.clk, intr_cpu_tb.rst, intr_cpu_tb.exti,
         // 取指 / 微码控制
         intr_cpu_tb.soc.cu.pc_pointing,
         intr_cpu_tb.soc.cu.past_pc,
         intr_cpu_tb.soc.cu.mc_mpc,
         intr_cpu_tb.soc.cu.mc_opcode,
         intr_cpu_tb.soc.cu.mc_ctrl_signal,
         intr_cpu_tb.soc.cu.ir_instruct_out,
         intr_cpu_tb.soc.cu.id_opcode,
         // 中断通路（出了问题主要看这几个）
         intr_cpu_tb.soc.cu.intr,
         intr_cpu_tb.soc.cu.isr_entry,
         intr_cpu_tb.soc.cu.interrupt_pending,
         intr_cpu_tb.soc.cu.isr_running,
         intr_cpu_tb.soc.ic.iret_addr,
         intr_cpu_tb.soc.nb_intr,
         intr_cpu_tb.soc.nb_irq_lines,
         intr_cpu_tb.soc.ic.irqs,
         intr_cpu_tb.soc.ic.isr_en,
         intr_cpu_tb.soc.ic.isr_global_en,
         // 寄存器堆写口
         intr_cpu_tb.soc.cu.rf.we,
         intr_cpu_tb.soc.cu.rf.wa,
         intr_cpu_tb.soc.cu.rf.wd);
   end

   // ---- 预装程序：清零整块 RAM，再读入 hex ----
   initial begin
      if (!$value$plusargs("hex=%s", hexpath))
        hexpath = "intr_cpu.hex";
      #1;
      // block0 只有 16K = 4096 字（doc/dma-design.md §3）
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
      nwr   = 0;
      wr_seen = 1'b0;

      $display("=== intr: 中断进入 + iret 返回单独测试 ===");
      $display("    镜像 %0s", hexpath);

      wait (rst == 0);

      while ((soc.cu.rf.u_ram.mem[15] !== MARK) && (cyc < MAXC)) begin
         @(posedge clk);
         cyc = cyc + 1;
      end
      timed_out = (soc.cu.rf.u_ram.mem[15] !== MARK);

      if (timed_out)
        $display("  !! 未在 %0d 拍内出现 marker 0xAA（流程跑飞 / 第二次中断没进来）—— 仍然全量采样", MAXC);
      else
        $display("    marker (r15=0x%08X) 出现在第 %0d 拍", soc.cu.rf.u_ram.mem[15], cyc);

      // ---- 采集日志 ----
      for (i = 0; i < LOGMAX; i = i + 1)
        logv[i] = memw(LOG_BASE + 4*i);

      term_at = -1;
      for (i = 0; i < LOGMAX; i = i + 1)
        if ((term_at < 0) && (logv[i] === LOG_END))
          term_at = i;
      nlog = (term_at >= 0) ? term_at : LOGMAX;

      // 日志现在**只有**主程序写（ISR0 的 marker 挪到了 0x3FC），所以
      // 不需要再剔掉 0xAA —— 每一条都应该是编号。
      nids = 0;
      for (i = 0; i < nlog; i = i + 1) begin
         if (nids < LOGMAX) ids[nids] = logv[i];
         nids = nids + 1;
      end

      // 两个 ISR 的证据都在固定地址，都不占日志
      have_aa = (memw(WIT0[15:0]) === 32'h000000AA);
      have_bb = (memw(WIT1[15:0]) === 32'h000000BB);

      order_ok = (nids == NID);
      for (i = 0; (i < nids) && (i < NID); i = i + 1)
        if (ids[i] !== (i + 1)) order_ok = 0;

      dup = 0;
      for (i = 0; i < nids; i = i + 1)
        for (j = i + 1; j < nids; j = j + 1)
          if (ids[i] === ids[j]) dup = dup + 1;

      // ---- 日志速查（诊断用）----
      $display("    日志(0x300 起, 结束符%s):", (term_at < 0) ? "缺失!" : "0x7FF");
      $write("      ");
      for (i = 0; i < nlog && i < 24; i = i + 1)
         $write("%03X ", logv[i]);
      $write("\n");

      $display("    状态: iret_addr=0x%08X isr_running=%b int=0x%08X(mask %b) iret=%b",
               soc.ic.iret_addr, soc.cu.isr_running, soc.cu.isr_entry,
               soc.ic.isr_en, soc.cu.iret_pending);
      $display("    中断源: exti=%b irq_lines=%b ic.irqs=%b global_en=%b",
               exti, soc.nb_irq_lines, soc.ic.irqs, soc.ic.isr_global_en);
      $display("    数据区写事务: %0d 次（期望 %0d）", nwr, EXP_WR);

      // ---- 6 项判定 ----
      chk("intr-taken",
          have_aa,
          have_aa ? "mem[0x3FC] == 0xAA：中断被进入、ISR0 执行了"
                  : "mem[0x3FC] != 0xAA：中断根本没被进入（看 interrupt_pending / exti 注入）");

      chk("intr-entry",
          seen_isr_entry,
          seen_isr_entry ? "pc 到达过 0x280：isr_entry 路由正确"
                         : "pc 从未到过 0x280：中断入口地址没送进 pc（abus_sel_isr_entry / pc_branch）");

      chk("ret-seqn",
          (term_at >= 0) && order_ok,
          ((term_at < 0) ? "日志没有结束符 0x7FF：主流程没跑完"
                         : (order_ok ? "日志恰好是 1..9：iret 返回地址正确"
                                     : "编号序列不是 1..9：iret 返回地址错了（+4 跳号 / -4 重跑）")));

      chk("ret-once",
          (dup == 0),
          (dup == 0) ? "没有编号重复：没有被回退重跑的指令"
                     : "有编号重复：iret 返回到了已执行过的指令（返回地址偏小）");

      chk("ret-wr-cnt",
          (nwr == EXP_WR),
          (nwr == EXP_WR) ? "数据区写事务条数正确：没有哪条 sw 被重跑或漏跑"
                          : "数据区写事务条数不对（多=某条 sw 被重跑, 返回地址偏小; 少=某条 sw 没执行/流程没跑完）");

      chk("ret-marker",
          (soc.cu.rf.u_ram.mem[15] === MARK),
          (soc.cu.rf.u_ram.mem[15] === MARK) ? "r15 == 0xAA：第二次中断进入并返回后主流程走到末尾"
                                        : "r15 != 0xAA：流程没走到末尾（可能卡在 wait2 等第二次中断）");

      chk("intr2-taken",
          have_bb,
          have_bb ? "mem[0x3F8] == 0xBB：iret 之后还能再次进入中断"
                  : "mem[0x3F8] != 0xBB：iret 之后再也没进中断（看 isr_running 有没有清零）");

      // ---- 中断返回地址（intr_ctrl 的 MMIO 0x3E0）：软件读 + 软件改 ----
      v_pc    = memw(WIT_PC[15:0]);
      v_redir = memw(WIT_REDIR[15:0]);

      chk("iret-read",
          pc_at_intr_seen && (v_pc === pc_at_intr),
          $sformatf("ISR0 lw 0x3E0 -> 0x%08X ; tb saw accept pc=0x%08X ; expect equal",
                    v_pc, pc_at_intr));

      // 用 if/else 而不是三元：iverilog 里 `cond ? "字面量" : $sformatf(...)`
      // 会报 "Data types bool and string of ternary do not match"。
      if (v_redir === 32'h000000CC)
        chk("iret-redir", 1'b1,
            "ISR1 wrote 0x3E0=0x200, iret landed on landing (wrote 0xCC)");
      else
        chk("iret-redir", 1'b0,
            $sformatf("mem[0x3DC]=0x%08X, expect 0xCC: iret was NOT redirected", v_redir));

      $display("    寄存器速查: r1=%08X r2=%08X r8=%08X r9=%08X r10=%08X r14=%08X r15=%08X",
               soc.cu.rf.u_ram.mem[1], soc.cu.rf.u_ram.mem[2], soc.cu.rf.u_ram.mem[8],
               soc.cu.rf.u_ram.mem[9], soc.cu.rf.u_ram.mem[10], soc.cu.rf.u_ram.mem[14],
               soc.cu.rf.u_ram.mem[15]);

      $display("INTR_CPU SUMMARY: %0d/%0d PASS, %0d FAIL", npass, N, nfail);
      if (nfail == 0)
        $display("INTR_CPU RESULT: PASS");
      else if (timed_out)
        $display("INTR_CPU RESULT: FAIL (%0d/%0d 项不符, 且未跑到 marker)", nfail, N);
      else
        $display("INTR_CPU RESULT: FAIL (%0d/%0d 项不符)", nfail, N);
      $finish;
   end

endmodule
