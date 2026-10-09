`timescale 1ns/1ns

// MyRISC-32 Remote Debug Testbench
// FIFO-based IPC — zero CPU when idle.
//
// Protocol:
//   1. Python creates /tmp/dbg_cmd.fifo (before starting VVP)
//   2. Testbench writes initial state to /tmp/dbg_rsp.txt
//   3. Testbench opens FIFO for reading → BLOCKS until Python opens write end
//   4. Python reads RSP, opens FIFO writer → testbench unblocks
//   5. Python writes command to FIFO; testbench reads, processes
//   6. Testbench writes result to RSP file, loops back to blocking FIFO read
//   7. "quit" → $finish
//
// NEVER use %s with a reg variable — iverilog pads with spaces.
// Use string literals + format codes directly with $fwrite.

module cputb_remote();

   reg clk = 0, rst = 0;
   reg [31:0] cycle_count = 0;
   reg [31:0] instr_count = 0;

   always #5 clk = ~clk;

   myrisc32_soc soc(.clk(clk), .rst(rst));

   wire prtf = soc.cu.req_ready &&
        soc.cu.mc.step == 0 && soc.cu.mc.opcode != 0;

   always @(posedge clk) cycle_count <= cycle_count + 1;
   always @(posedge prtf) instr_count <= instr_count + 1;

   // Debug state
   reg        dbg_running;
   reg [31:0] dbg_step_left;
   reg [31:0] dbg_bp [0:7];
   reg [2:0]  dbg_bp_cnt;
   integer    cmd_fd, rsp_fd;
   reg [255:0] cmd_buf;

   // Byte-slice wires
   wire [7:0] b0  = cmd_buf[7:0];
   wire [7:0] b1  = cmd_buf[15:8];
   wire [7:0] b2  = cmd_buf[23:16];
   wire [7:0] b3  = cmd_buf[31:24];
   wire [7:0] b4  = cmd_buf[39:32];
   wire [7:0] b5  = cmd_buf[47:40];
   wire [7:0] b6  = cmd_buf[55:48];
   wire [7:0] b7  = cmd_buf[63:56];
   wire [7:0] b8  = cmd_buf[71:64];
   wire [7:0] b9  = cmd_buf[79:72];
   wire [7:0] ba  = cmd_buf[87:80];
   wire [7:0] bb  = cmd_buf[95:88];

   // ─── State dump (opens/closes file) ───

   task dump_state;
      integer ri;
      begin
         rsp_fd = $fopen("/tmp/dbg_rsp.txt", "w");
         if (rsp_fd) begin
            $fwrite(rsp_fd, "state:\n");
            $fwrite(rsp_fd, "pc=%h\n", soc.cu.pc.pointing);
            $fwrite(rsp_fd, "instr=%h\n", soc.cu.id.instruct);
            $fwrite(rsp_fd, "cycles=%0d\n", cycle_count);
            $fwrite(rsp_fd, "instrs=%0d\n", instr_count);
            $fwrite(rsp_fd, "r0=00000000\n");
            for (ri = 1; ri <= 15; ri = ri + 1)
              $fwrite(rsp_fd, "r%0d=%h\n", ri, soc.cu.rf.u_ram.mem[ri]);
            $fwrite(rsp_fd, ".\n");
            $fclose(rsp_fd);
         end
      end
   endtask

   // 宽 RAM 是字数组（soc.mem.ram.mem[字地址]），这里按字节读（小端）
   function [7:0] ramb;
      input [31:0] a;
      ramb = soc.mem.ram.mem[a[15:2]] >> (8*a[1:0]);
   endfunction

   // ─── Memory dump ───

   task dump_mem;
      input [31:0] start;
      input [31:0] cnt;
      integer mi;
      reg [31:0] addr, dword;
      begin
         rsp_fd = $fopen("/tmp/dbg_rsp.txt", "w");
         if (rsp_fd) begin
            $fwrite(rsp_fd, "mem:\n");
            for (mi = 0; mi < cnt; mi = mi + 1) begin
               addr = start + (mi << 2);
               dword = {ramb(addr+3), ramb(addr+2), ramb(addr+1), ramb(addr)};
               $fwrite(rsp_fd, "%h:%h\n", addr, dword);
            end
            $fwrite(rsp_fd, ".\n");
            $fclose(rsp_fd);
         end
      end
   endtask

   // ─── Byte extraction ───

   function [7:0] gb;
      input [7:0] ix;
      begin
         case (ix)
            0: gb = cmd_buf[7:0];
            1: gb = cmd_buf[15:8];
            2: gb = cmd_buf[23:16];
            3: gb = cmd_buf[31:24];
            4: gb = cmd_buf[39:32];
            5: gb = cmd_buf[47:40];
            6: gb = cmd_buf[55:48];
            7: gb = cmd_buf[63:56];
            8: gb = cmd_buf[71:64];
            9: gb = cmd_buf[79:72];
           10: gb = cmd_buf[87:80];
           11: gb = cmd_buf[95:88];
           12: gb = cmd_buf[103:96];
           13: gb = cmd_buf[111:104];
           14: gb = cmd_buf[119:112];
           15: gb = cmd_buf[127:120];
           default: gb = 0;
         endcase
      end
   endfunction

   function [31:0] hex_val;
      input [7:0] pos;
      reg [7:0] c; reg [31:0] v;
      integer ix; reg stop;
      begin
         v = 0; stop = 0; ix = pos;
         while (ix < 32 && !stop) begin
            c = gb(ix);
            if (c == 0 || c == 10 || c == 13 || c == " ") stop = 1;
            else if (c >= "0" && c <= "9") v = (v << 4) | (c - 8'h30);
            else if (c >= "a" && c <= "f") v = (v << 4) | (c - 8'h57);
            else if (c >= "A" && c <= "F") v = (v << 4) | (c - 8'h37);
            else if (c != "x" && c != "X") stop = 1;
            ix = ix + 1;
         end
         hex_val = v;
      end
   endfunction

   function [31:0] dec_val;
      input [7:0] pos;
      reg [7:0] c; reg [31:0] v;
      integer ix; reg stop;
      begin
         v = 0; stop = 0; ix = pos;
         while (ix < 32 && !stop) begin
            c = gb(ix);
            if (c >= "0" && c <= "9") v = v * 10 + (c - 8'h30);
            else stop = 1;
            ix = ix + 1;
         end
         dec_val = v;
      end
   endfunction

   task open_fifo;
      begin
         cmd_fd = $fopen("/tmp/dbg_cmd.fifo", "r");
      end
   endtask

   task read_cmd;
      reg [255:0] rev;
      reg [7:0] i, len;
      begin
         cmd_buf = 0;
         if (cmd_fd) begin
            void'($fgets(cmd_buf, cmd_fd));
            // $fgets stores bytes reversed (last char at bit 0).
            // Reverse and LSB-align so first char is at bit 0.
            if (cmd_buf != 0) begin
               rev = cmd_buf;
               cmd_buf = 0;
               // Find string length (non-zero bytes from bit 0 upward)
               len = 0;
               for (i = 0; i < 32; i = i + 1)
                  if (rev[8*i +: 8] != 0) len = i + 1;
               // Reverse bytes into correct order at bit 0
               for (i = 0; i < len; i = i + 1)
                  cmd_buf[8*i +: 8] = rev[8*(len-1-i) +: 8];
            end
         end
      end
   endtask

   // ─── Process one command ───

   task process_cmd;
      reg [31:0] bp_addr, ma, mc;
      reg [7:0] m0, m1, m2, m3, m4, m5;
      reg cmddone, skip;
      integer mi;
      begin
         dbg_running = 0;
         dbg_step_left = 0;

         skip = (cmd_buf == 0 || b0 == 8'h0A || b0 == "R");
         if (!skip) begin

         m0 = b0; m1 = b1; m2 = b2; m3 = b3; m4 = b4; m5 = b5;
         cmddone = 0;

         if (!cmddone && m0=="s" && m1=="t" && m2=="e" && m3=="p") begin
            dbg_running = 1;
            dbg_step_left = (m4 == " ") ? dec_val(5) : 1;
            if (dbg_step_left == 0) dbg_step_left = 1;
            cmddone = 1;
         end

         if (!cmddone && ((m0=="r"&&m1=="u"&&m2=="n")||(m0=="g"&&m1=="o"))) begin
            dbg_running = 1; dbg_step_left = 0; cmddone = 1;
         end

         if (!cmddone && m0=="r" && m1=="e" && m2=="g") begin
            if (m3=="s" || m3==0 || m3==10 || m3==13) dump_state();
            else if (m3 == " ") begin
               integer rn; rn = dec_val(4);
               if (rn >= 0 && rn <= 15) begin
                  rsp_fd = $fopen("/tmp/dbg_rsp.txt", "w");
                  if (rsp_fd) begin
                     $fwrite(rsp_fd, "reg:\n");
                     if (rn==0) $fwrite(rsp_fd, "r0=00000000\n");
                     else $fwrite(rsp_fd, "r%0d=%h\n", rn, soc.cu.rf.u_ram.mem[rn]);
                     $fwrite(rsp_fd, ".\n");
                     $fclose(rsp_fd);
                  end
               end
            end
            cmddone = 1;
         end

         if (!cmddone && m0=="p"&&m1=="c"&&(m2==0||m2==10||m2==13)) begin
            rsp_fd = $fopen("/tmp/dbg_rsp.txt", "w");
            if (rsp_fd) begin
               $fwrite(rsp_fd, "pc=%h\n", soc.cu.pc.pointing);
               $fwrite(rsp_fd, ".\n");
               $fclose(rsp_fd);
            end
            cmddone=1;
         end

         if (!cmddone && m0=="m"&&m1=="e"&&m2=="m") begin
            ma = hex_val(4); mc = 1;
            if (bb==" "||ba==" "||b9==" "||b8==" "||b7==" "||b6==" "||b5==" "||b4==" ") mc = dec_val(5);
            if (mc > 256) mc = 256;
            dump_mem(ma, mc); cmddone = 1;
         end

         if (!cmddone && m0=="b"&&m1=="r"&&m2=="e"&&m3=="a"&&m4=="k") begin
            if (m5 == " ") begin
               if (b6 == "l") begin
                  rsp_fd = $fopen("/tmp/dbg_rsp.txt", "w");
                  if (rsp_fd) begin
                     $fwrite(rsp_fd, "bps:\n");
                     if (dbg_bp_cnt==0) $fwrite(rsp_fd, "  none\n");
                     for (mi=0; mi<dbg_bp_cnt; mi=mi+1)
                       $fwrite(rsp_fd, "  %0d: PC=%h\n", mi, dbg_bp[mi]);
                     $fwrite(rsp_fd, ".\n");
                     $fclose(rsp_fd);
                  end
               end else if (b6 == "d") begin
                  integer di; di = dec_val(10);
                  rsp_fd = $fopen("/tmp/dbg_rsp.txt", "w");
                  if (rsp_fd) begin
                     if (di>=0 && di<dbg_bp_cnt) begin
                        for (mi=di; mi<dbg_bp_cnt-1; mi=mi+1) dbg_bp[mi]=dbg_bp[mi+1];
                        dbg_bp_cnt = dbg_bp_cnt - 1;
                        $fwrite(rsp_fd, "bp %0d deleted\n", di);
                     end
                     $fwrite(rsp_fd, ".\n");
                     $fclose(rsp_fd);
                  end
               end else begin
                  rsp_fd = $fopen("/tmp/dbg_rsp.txt", "w");
                  if (rsp_fd) begin
                     if (dbg_bp_cnt < 8) begin
                        bp_addr=hex_val(6); dbg_bp[dbg_bp_cnt]=bp_addr;
                        dbg_bp_cnt=dbg_bp_cnt+1;
                        $fwrite(rsp_fd, "bp %0d at %h\n", dbg_bp_cnt-1, bp_addr);
                     end else $fwrite(rsp_fd, "max 8\n");
                     $fwrite(rsp_fd, ".\n");
                     $fclose(rsp_fd);
                  end
               end
            end cmddone = 1;
         end

         if (!cmddone && ((m0=="h"&&m1=="e"&&m2=="l"&&m3=="p")||m0=="?")) begin
            rsp_fd = $fopen("/tmp/dbg_rsp.txt", "w");
            if (rsp_fd) begin
               $fwrite(rsp_fd, "cmds: step|run|reg|pc|mem|break|reset|cycles|quit\n");
               $fwrite(rsp_fd, ".\n");
               $fclose(rsp_fd);
            end
            cmddone=1;
         end

         if (!cmddone && m0=="h"&&m1=="a"&&m2=="l"&&m3=="t") cmddone=1;

         if (!cmddone && m0=="c"&&m1=="y"&&m2=="c") begin
            rsp_fd = $fopen("/tmp/dbg_rsp.txt", "w");
            if (rsp_fd) begin
               $fwrite(rsp_fd, "cycles=%0d instrs=%0d\n", cycle_count, instr_count);
               $fwrite(rsp_fd, ".\n");
               $fclose(rsp_fd);
            end
            cmddone=1;
         end

         if (!cmddone && m0=="r"&&m1=="e"&&m2=="s"&&m3=="e"&&m4=="t") begin
            rst=1; #30; rst=0; cmddone=1;
         end

         if (!cmddone && ((m0=="q"&&m1=="u"&&m2=="i"&&m3=="t")||
                          (m0=="e"&&m1=="x"&&m2=="i"&&m3=="t"))) begin
            $finish; cmddone=1;
         end

         if (!cmddone) cmddone = 1;
         end
      end
   endtask

   // ==========================================================
   // State Machine
   // ==========================================================

   localparam ST_INIT = 0, ST_WAIT = 1, ST_HALT = 2, ST_RUN = 3;
   reg [3:0] state;
   reg need_dump;

   always @(posedge clk) begin
      case (state)
        ST_INIT: begin
           cycle_count <= 0; instr_count <= 0;
           dbg_running <= 0; dbg_step_left <= 0;
           dbg_bp_cnt <= 0;
           rst <= 1;
           state <= ST_WAIT;
           $display("Ready");
        end

        ST_WAIT: begin
           cycle_count <= cycle_count + 1;
           if (cycle_count >= 4) begin
              rst <= 0;
              state <= ST_HALT;
              need_dump <= 1;
           end
        end

        ST_HALT: begin
           if (need_dump) begin
              dump_state();
              rsp_fd = $fopen("/tmp/dbg_rsp.txt", "a");
              if (rsp_fd) begin
                 $fwrite(rsp_fd, "halted\n.\n");
                 $fclose(rsp_fd);
              end
              need_dump = 0;
           end
           read_cmd();
           if (cmd_buf != 0) begin
              process_cmd();
              if (dbg_running) begin
                 state <= ST_RUN;
              end
              need_dump <= 1;
           end
        end

        ST_RUN: begin
           if (!dbg_running) begin
              $display("ST_RUN -> ST_HALT at cycle=%0d", cycle_count);
              state <= ST_HALT;
              need_dump <= 1;
           end else if (cycle_count % 5000 == 0) begin
              $display("ST_RUN: cycle=%0d dbg_running=%0d step_left=%0d",
                       cycle_count, dbg_running, dbg_step_left);
           end
        end
      endcase
   end

   // Step counter & breakpoints
   always @(posedge prtf) begin
      if (dbg_running) begin
         if (dbg_step_left > 0) begin
            dbg_step_left <= dbg_step_left - 1;
            if (dbg_step_left == 1) dbg_running <= 0;
         end
         if (dbg_bp_cnt > 0) begin integer bi;
            for (bi = 0; bi < dbg_bp_cnt; bi = bi + 1)
              if (dbg_bp[bi] == soc.cu.pc.pointing) dbg_running <= 0;
         end
      end
   end

   initial begin
`ifdef WAVE
      $dumpfile("/tmp/wave.vcd");
      $dumpvars(0, cputb_remote);
`endif
      open_fifo();
      state = ST_INIT;
   end

endmodule
