// ============================================================
//  cputb-dbgr-v2 — 许可驱动的 MyRISC-32 调试器
//
//  基于 testclk 设计模式：
//    1. 时钟由许可驱动（cycle=N / exec=N）
//    2. initial 块串行执行（无状态机）
//    3. $fgets 阻塞 → $sscanf 解析 → 吐时钟 → $display 输出
//    4. $feof 检测写端断开 → 自动重连
//
//  用户只需要:
//    $ cat > /tmp/debugger.fifo
//    > cycle=5
//    > exec=3
//    > dump reg
//    > ^D (断连)
//
//  所有输出走 $display 到 stdout。
// ============================================================

`timescale 1ns/1ns

module cputb_dbgr;

   // ===== 配置参数 =====
   parameter MAX_INST_TIMEOUT = 100000;   // 单条指令最大时钟周期

   // ===== 信号 =====
   reg clk = 0, rst = 0;
   reg [31:0] cycle_count = 0;

   integer fd;
   integer val, addr_val, data_val, cnt_val;
   integer i, ret;
   reg [8*256:1] line;
   reg [8*64:1]  tok1, tok2;

   // 指令完成标志
   wire prtf = soc.cu.req_ready &&
        soc.cu.mc.step == 0 && soc.cu.mc.opcode != 0;

   // 断点阵列 (最多 8 个)
   reg [31:0] bp [0:7];
   reg [2:0]  bp_cnt = 0;

   // ===== 波形导出 =====
   reg        wave_enabled = 0;
   reg [8*256:1] wave_path = "/tmp/dbgr_wave.vcd";

   // ===== SoC 实例化 =====
   myrisc32_soc soc(.clk(clk), .rst(rst), .exti(5'b0));

   //虚拟终端实例化(作为从机)
   virt_term vt(.clk(soc.usart1_clkout),
		.rst(rst),
		.tx(soc.usart1_tx),
		.rx(soc.usart1_rx)
		);
   
   assign soc.usart1_clkin = soc.usart1_clkout;
   
   // ========================================================
   //  时钟原语
   // ========================================================

   // 吐一个完整时钟周期（正沿 + 负沿 + delta 让 NBA 传播）
   task tick;
      begin
         #5 clk = ~clk;
         #0;
         #5 clk = ~clk;
         #0;
         cycle_count = cycle_count + 1;
      end
   endtask

   // 吐 N 个时钟周期
   task tick_n;
      input integer n;
      integer i;
      begin
         for (i = 0; i < n; i = i + 1) tick();
      end
   endtask

   // ========================================================
   //  指令执行
   // ========================================================

   // 等待一条指令完成（prtf 上升沿）
   task exec_one_inst;
      reg prtf_prev, prtf_cur;
      reg done;
      integer timeout;
      begin
         prtf_prev = prtf;
         timeout = 0;
         done = 0;
         while (!done) begin
            tick();
            prtf_cur = prtf;
            if (prtf_cur && !prtf_prev) done = 1;  // prtf↑ = 指令完成
            prtf_prev = prtf_cur;
            timeout = timeout + 1;
            if (timeout > MAX_INST_TIMEOUT) begin
               $display(">> [WARN] instruction timeout (%0d cycles, PC=0x%h)",
                        MAX_INST_TIMEOUT, soc.cu.pc.pointing);
               done = 1;
            end
         end
      end
   endtask

   // ========================================================
   //  导出任务
   // ========================================================

   task dump_regs;
      integer ri;
      begin
         $display("===== Registers =====");
         $display("  PC      = 0x%08h", soc.cu.pc.pointing);
         $display("  next_instr = 0x%08h", soc.cu.id.instruct);
         $display("  r0 (zero) = 0x%08h", 32'h0);
         for (ri = 1; ri <= 15; ri = ri + 1)
            $display("  r%-2d       = 0x%08h", ri, soc.cu.rf.regs[ri]);
         $display("  cycles    = %0d", cycle_count);
      end
   endtask

   task dump_one_reg;
      input integer idx;
      begin
         if (idx == 0)
            $display("  r0 (zero) = 0x%08h", 32'h0);
         else if (idx >= 1 && idx <= 15)
            $display("  r%0d = 0x%08h", idx, soc.cu.rf.regs[idx]);
         else
            $display("  [ERROR] r%d out of range (0-15)", idx);
      end
   endtask

   // 宽 RAM 是字数组（soc.mem.ram.mem[字地址]），这里按字节读（小端）
   function [7:0] ramb;
      input [31:0] a;
      ramb = soc.mem.ram.mem[a[15:2]] >> (8*a[1:0]);
   endfunction

   task dump_mem;
      input integer start_addr;
      input integer word_count;
      integer mi;
      reg [31:0] addr, dword;
      begin
         $display("===== Memory (addr:word) =====");
         for (mi = 0; mi < word_count; mi = mi + 1) begin
            addr = start_addr + (mi << 2);
            dword = {ramb(addr+3), ramb(addr+2), ramb(addr+1), ramb(addr)};
            $display("  0x%08h: 0x%08h", addr, dword);
         end
      end
   endtask

   // ========================================================
   //  波形导出任务
   // ========================================================

   task wave_start;
      begin
         $dumpfile(wave_path);
         $dumpvars(0, soc);  // SoC 全部信号
         $dumpvars(0, vt);   // 虚拟终端全部信号
         wave_enabled = 1;
         $display(">>> 波形导出已启动: %s (soc + vt)", wave_path);
      end
   endtask

   task wave_on;
      begin
         if (wave_enabled) begin
            $display(">>> 波形已在导出中: %s", wave_path);
         end else begin
            wave_start();
         end
      end
   endtask

   task wave_off;
      begin
         if (!wave_enabled) begin
            $display(">>> 波形不在导出中");
         end else begin
            $dumpoff;
            wave_enabled = 0;
            $display(">>> 波形导出已停止");
         end
      end
   endtask

   // ========================================================
   //  写任务（时钟停摆时直接赋值）
   // ========================================================

   task write_reg;
      input integer idx;
      input [31:0] val;
      begin
         if (idx >= 1 && idx <= 15) begin
            soc.cu.rf.regs[idx] = val;
            $display(">> reg[%0d] <= 0x%08h", idx, val);
         end else
            $display("  [ERROR] r%d is read-only", idx);
      end
   endtask

   task write_mem;
      input integer addr;
      input [31:0]  val;
      begin
	 if((addr & 32'hFFFF_0000) == 32'h0)	//片选不外露，这里直接判地址: 只写 RAM 窗口(<64K)
	   begin
`define wrmem_debug(idx) soc.mem.ram.mem[(addr + idx) >> 2][(((addr + idx) & 3) * 8) +: 8] = val[(idx+1) * 8 - 1 : idx * 8]
	      `wrmem_debug(0);
	      `wrmem_debug(1);
	      `wrmem_debug(2);
	      `wrmem_debug(3);
`undef wrmem_debug(idx)
	      $display(">> mem[0x%h] <= 0x%08h", addr, val);
	   end
	 else $display("addr not match mem, no operate");
      end
      
   endtask

   // ========================================================
   //  帮助
   // ========================================================

   task print_help;
      begin
         $display("================================================");
         $display("  cputb-dbgr-v2 — MyRISC-32 Debugger");
         $display("");
         $display("  Clock control:");
         $display("    cycle N / s [N]   Run clk for N cycles (default 1)");
         $display("");
         $display("  Instruction execution:");
         $display("    exec N / n [N]    Execute N instructions (default 1)");
         $display("    jmp 0xN / j 0xN    Set PC to N (hex/dec)");
         $display("    run / r           Run until breakpoint");
         $display("");
         $display("  Dump:");
         $display("    dump reg / d r    Dump all registers");
         $display("    dump reg N / d r N  Dump one register");
         $display("    dump mem N [M] / d m N [M]  Dump M words at addr N");
         $display("");
         $display("  Write:");
         $display("    write reg / w r     Write val to rN");
         $display("    write mem / w m     Write val to mem[addr]");
         $display("");
         $display("  Breakpoints:");
         $display("    break set N / b s N   Set breakpoint at PC=N");
         $display("    break list / b l      List breakpoints");
         $display("    break del N / b d N   Delete breakpoint N");
         $display("");
         $display("  Wave (VCD):");
         $display("    wave on / wv on       Start VCD dump (soc + vt)");
         $display("    wave off / wv off     Stop VCD dump");
         $display("    wave status / wv st   Show wave status");
         $display("    wave file / wv file   Set VCD path");
         $display("    wave restart / wv rst Restart VCD dump");
         $display("    wave once / wv oc     Snapshot current state");
         $display("");
         $display("  Misc:");
         $display("    reset / rs        Reset CPU");
         $display("    help / h          This help");
         $display("    quit / q          $finish");
         $display("================================================");
      end
   endtask

   // ========================================================
   //  FIFO 主循环
   //
   //  三层阻塞，零轮询：
   //    1. $fopen  → 阻塞等写端连接
   //    2. $fgets  → 阻塞等命令到达
   //    3. $feof   → 写端断开后返回 1，自动重连
   // ========================================================

   initial begin
      // 上电复位
      $display("--- CPU reset ---");
      rst = 1;
      tick_n(1);
      rst = 0;
      $display("--- Ready (PC=0x%h, instr=0x%08h) ---",
               soc.cu.pc.pointing, soc.cu.id.instruct);

      while (1) begin
         $display("--- Opening FIFO: /tmp/debugger.fifo ---");
         fd = $fopen("/tmp/debugger.fifo", "r");

         if (fd == 0) begin
            $display("FIFO open failed, retrying in 1000ns...");
            #1000;
         end else begin
            $display("--- Writer connected ---");

            while (!$feof(fd)) begin
               ret = $fgets(line, fd);
               if (ret) begin

                  // ============ 统一多令牌解析 ============
                  tok1 = ""; tok2 = "";
                  ret = $sscanf(line, "%s", tok1);

                  case (tok1)
                    "cycle", "s": begin  // s = step(cycle)
                       val = 1;
                       ret = $sscanf(line, "%s %d", tok1, val);
                       $display(">> cycle %0d", val);
                       tick_n(val);
                       $display(">> done: %0d cycles (total %0d)", val, cycle_count);
                    end

                    "exec", "n": begin  // n = next(instruction)
                       val = 1;
                       ret = $sscanf(line, "%s %d", tok1, val);
                       $display(">> exec %0d inst (PC=0x%h)", val, soc.cu.pc.pointing);
                       for (i = 0; i < val; i = i + 1) exec_one_inst();
                       $display(">> done: %0d inst, PC=0x%h", val, soc.cu.pc.pointing);
                    end

                    "jmp", "j": begin  // j = jump
                       reg do_jmp;
                       val = 0; do_jmp = 0;
                       if ($sscanf(line, "%s 0x%h", tok1, val) >= 2) begin
                          val = val & (~32'h3); do_jmp = 1;
                       end else if ($sscanf(line, "%s %d", tok1, val) >= 2) begin
                          val = val & (~32'h3); do_jmp = 1;
                       end else
                          $display("  [ERROR] usage: jmp 0xN  or  jmp N");
                       if (do_jmp) begin
                          //force soc.cu.pc.fw_en = 1;
                          //force soc.cu.pc.abs_addr = 1;
                          force soc.cu.pc.branch_sign = 1;
                          force soc.cu.pc.branch_offset = val;
                          #5 clk = 1; #0; #5 clk = 0; #0;  // 一个时钟周期
                          //release soc.cu.pc.fw_en;
                          //release soc.cu.pc.abs_addr;
                          release soc.cu.pc.branch_sign;
                          release soc.cu.pc.branch_offset;
                          // 重置微码状态机 + 指令寄存器，重新 fetch
                          soc.cu.mc.mpc = 0;	//旧的 soc.cu.mc.step = 0 不能用: step 在 mcode_ctrl_v2.v:65 是 mpc 的派生 wire；opcode 归 0 时把 mpc 归零即等价
                          soc.cu.mc.opcode = 0;
                          soc.cu.ir.instruct_out = 0;
                          $display(">> PC set to 0x%h", soc.cu.pc.pointing);
                       end
                    end

                    "run", "r": begin  // r = run
                       reg hit;
                       integer bi;
                       hit = 0;
                       $display(">> run (breakpoints active, PC=0x%h)", soc.cu.pc.pointing);
                       while (!hit) begin
                          exec_one_inst();
                          if (bp_cnt > 0) begin
                             bi = 0;
                             while (bi < bp_cnt && !hit) begin
                                if (bp[bi] <= soc.cu.pc.pointing) begin
                                   $display(">> BREAKPOINT %0d hit at PC=0x%h", bi, soc.cu.pc.pointing);
                                   hit = 1;
                                end
                                bi = bi + 1;
                             end
                          end
                       end
                       $display(">> run stopped (PC=0x%h)", soc.cu.pc.pointing);
                    end

                    "dump", "d": begin  // d = dump
                       if ($sscanf(line, "%s %s", tok1, tok2) >= 2) begin
                          case (tok2)
                            "reg", "r": begin  // r = register
                               if ($sscanf(line, "%s %s %d", tok1, tok2, val) >= 3)
                                  dump_one_reg(val);
                               else
                                  dump_regs();
                            end
                            "mem", "m": begin  // m = memory
                               addr_val = 0; cnt_val = 1;
                               ret = $sscanf(line, "%s %s %d %d", tok1, tok2, addr_val, cnt_val);
                               if (ret >= 3)
                                  dump_mem(addr_val, cnt_val);
                               else
                                  $display("  [ERROR] usage: dump mem addr [cnt]");
                            end
                            default: $display("  [ERROR] unknown dump target: %s", tok2);
                          endcase
                       end else
                          $display("  [ERROR] usage: dump reg|mem ...");
                    end

                    "write", "w": begin  // w = write
                       if ($sscanf(line, "%s %s", tok1, tok2) >= 2) begin
                          case (tok2)
                            "reg", "r": begin  // r = register
                               // 支持 hex（0xdead）和 decimal（57005）
                               addr_val = 0; data_val = 0;
                               ret = $sscanf(line, "%s %s %d 0x%h", tok1, tok2, addr_val, data_val);
                               if (ret < 4) ret = $sscanf(line, "%s %s %d %d", tok1, tok2, addr_val, data_val);
                               if (ret >= 4) 
                                  write_reg(addr_val, data_val);
                               else
                                  $display("  [ERROR] usage: write reg idx val");
                            end
                            "mem", "m": begin  // m = memory
                               addr_val = 0; data_val = 0;
                               ret = $sscanf(line, "%s %s 0x%h 0x%h", tok1, tok2, addr_val, data_val);
                               if (ret < 4) ret = $sscanf(line, "%s %s %d 0x%h", tok1, tok2, addr_val, data_val);
                               if (ret < 4) ret = $sscanf(line, "%s %s %d %d", tok1, tok2, addr_val, data_val);
                               if (ret >= 4)
                                  write_mem(addr_val, data_val);
                               else
                                  $display("  [ERROR] usage: write mem addr val");
                            end
                            default: $display("  [ERROR] unknown write target: %s", tok2);
                          endcase
                       end else
                          $display("  [ERROR] usage: write reg|mem ...");
                    end

                    "break", "b": begin  // b = break
                       if ($sscanf(line, "%s %s", tok1, tok2) >= 2) begin
                          case (tok2)
                            "set", "s": begin  // s = set
                               if ($sscanf(line, "%s %s %d", tok1, tok2, val) >= 3) begin
                                  if (bp_cnt < 8) begin
                                     bp[bp_cnt] = val;
                                     $display(">> breakpoint %0d set at PC=0x%h", bp_cnt, val);
                                     bp_cnt = bp_cnt + 1;
                                  end else
                                     $display("  [ERROR] max 8 breakpoints");
                               end else
                                  $display("  [ERROR] usage: break set PC");
                            end
                            "list", "l": begin  // l = list
                               if (bp_cnt == 0)
                                  $display(">> No breakpoints");
                               else begin
                                  integer bi;
                                  for (bi = 0; bi < bp_cnt; bi = bi + 1)
                                     $display("  bp[%0d] = 0x%h", bi, bp[bi]);
                               end
                            end
                            "del", "d": begin  // d = del
                               if ($sscanf(line, "%s %s %d", tok1, tok2, val) >= 3) begin
                                  if (val >= 0 && val < bp_cnt) begin
                                     for (i = val; i < bp_cnt - 1; i = i + 1)
                                        bp[i] = bp[i+1];
                                     bp_cnt = bp_cnt - 1;
                                     $display(">> breakpoint %0d deleted", val);
                                  end else
                                     $display("  [ERROR] breakpoint %0d not found", val);
                               end else
                                  $display("  [ERROR] usage: break del idx");
                            end
                            default: $display("  [ERROR] usage: break set|list|del");
                          endcase
                       end else
                          $display("  [ERROR] usage: break ...");
                    end

                    "reset", "rs": begin  // rs = reset
                       $display(">> Reset CPU");
                       rst = 1;
                       tick_n(1);
                       rst = 0;
                       cycle_count = 0;
                       bp_cnt = 0;
                       $display(">> Reset complete (PC=0x%h)", soc.cu.pc.pointing);
                    end

                    "wave", "wv": begin  // wv = wave
                       if ($sscanf(line, "%s %s", tok1, tok2) >= 2) begin
                          case (tok2)
                            "on", "start": wave_on();
                            "off", "stop": wave_off();
                            "status", "st": begin
                               $display(">>> Wave: %s | file=%s",
                                        wave_enabled ? "ON" : "OFF", wave_path);
                            end
                            "file": begin
                               reg [8*256:1] fpath;
                               if ($sscanf(line, "%s %s %s", tok1, tok2, fpath) >= 3) begin
                                  wave_path = fpath;
                                  $display(">>> 波形路径: %s", wave_path);
                               end else
                                  $display("  [ERROR] usage: wave file <path>");
                            end
                            "restart", "rst": begin
                               wave_off();
                               wave_on();
                            end
                            "once", "oc": begin
                               $dumpall;
                               $display(">>> 快照已写入: %s", wave_path);
                            end
                            default: $display("  [ERROR] usage: wave on|off|status|file|restart|once");
                          endcase
                       end else
                          $display("  [ERROR] usage: wave <subcmd> [args]");
                    end

                    "help", "h": print_help();  // h = help

                    "quit", "q": begin  // q = quit
                       $display(">> Quit");
                       $finish;
                    end

                    default: $display("  [ERROR] unknown command: %s", tok1);
                  endcase
               end
            end

            $display("--- Writer disconnected, reconnecting ---");
            $fclose(fd);
         end
      end
   end

endmodule
