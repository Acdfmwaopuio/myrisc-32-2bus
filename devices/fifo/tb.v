//=====================================================================
// tb.v —— devices/fifo/fifo_ctrl.v 的测试台（顶层模块名 fifo_ctrl_tb）
//
// 编译运行（在 devices/fifo/ 下）：
//   iverilog -g2012 -s fifo_ctrl_tb -o /tmp/fifo_tb.vvp \
//            fifo_ctrl.v dual_port_mem.v tb.v
//   vvp /tmp/fifo_tb.vvp            # 波形写到 /tmp/fifo_ctrl_tb.vcd
//
// 被测契约：
//   * 指针 11bit（queue_head/queue_tail）+ 2048 深存储器 → 可用容量 2047，
//     head==tail 为空、head==tail+1 为满（浪费 1 格）
//   * 复位后空；满时写忽略、空时读忽略；读请求后 1 个时钟 rdata 有效
//   * 先入先出顺序正确，指针能跨 2047 -> 0 回绕
//   * 未满时同一拍 push+pop 都生效
//   * 谁读谁写由 queue_head/queue_tail 的注释与 dualport_mem 的端口连接约定，
//     本 TB 只按行为判：写进去的数据必须按先入先出顺序读出来，标志与记分板
//     一致。（dut.queue_head/queue_tail 只用来打诊断信息，白盒引用的写法与
//     tbs/usart-ctrl-tb.v 里的 uc.req_done 一致。）
//=====================================================================
`timescale 1ns/1ps

module fifo_ctrl_tb;
   localparam CAP = 2047;           // 11bit 指针 + 2048 深存储器 → 2047 个元素

   reg        clk = 0, rst = 1;
   reg        req_wr = 0, req_rd = 0;
   reg  [7:0] wdata = 0;
   wire [7:0] rdata;
   wire       is_full, is_empty;

   fifo_ctrl dut (.wdata(wdata), .rdata(rdata), .req_wr(req_wr), .req_rd(req_rd),
                  .clk(clk), .rst(rst), .is_full(is_full), .is_empty(is_empty));

   always #5 clk = ~clk;

   // ---- 记分板 ----
   reg  [7:0] exp_q [0:CAP-1];
   integer    cnt = 0, widx = 0, ridx = 0;
   integer    checks = 0, errors = 0, shown = 0, i;
   integer    sec_err = 0;

   task chk(input ok, input [8*64-1:0] msg);
      begin
         checks = checks + 1;
         if (!ok) begin
            errors = errors + 1;
            $display("  [FAIL] %0s (t=%0t)", msg, $time);
         end
      end
   endtask

   // 每节收尾：打印本节失败数（后面的数据错不逐条刷屏，只计数）
   task sec(input [8*16-1:0] name);
      begin
         $display("  -> %0s: 本节失败 %0d 项", name, errors - sec_err);
         sec_err = errors;
      end
   endtask

   // 标志检查：is_full / is_empty 端口 与记分板一致
   task chk_flags(input [8*96-1:0] where);
      begin
         checks = checks + 1;
         if (is_full !== (cnt == CAP)) begin
            errors = errors + 1;
            $display("  [FAIL] %0s is_full=%b 期望 %b (cnt=%0d head=%0d tail=%0d)",
                     where, is_full, (cnt == CAP), cnt, dut.queue_head, dut.queue_tail);
         end
         checks = checks + 1;
         if (is_empty !== (cnt == 0)) begin
            errors = errors + 1;
            $display("  [FAIL] %0s is_empty=%b 期望 %b (cnt=%0d head=%0d tail=%0d)",
                     where, is_empty, (cnt == 0), cnt, dut.queue_head, dut.queue_tail);
         end
      end
   endtask

   // 复位
   task do_reset;
      begin
         rst = 1; req_wr = 0; req_rd = 0; wdata = 0;
         repeat (3) @(negedge clk);
         rst = 0;
         @(negedge clk);
         cnt = 0; widx = 0; ridx = 0;
      end
   endtask

   // 压入一个字节（req_wr 保持 1 个时钟）
   task push(input [7:0] d);
      begin
         @(negedge clk); req_wr = 1; req_rd = 0; wdata = d;
         @(negedge clk); req_wr = 0;
         if (cnt < CAP) begin
            exp_q[widx] = d;
            widx = (widx + 1) % CAP;
            cnt  = cnt + 1;
         end
      end
   endtask

   // 弹出一个字节并比对（req_rd 保持 1 个时钟，之后 rdata 有效）
   task pop(input [7:0] exp);
      begin
         @(negedge clk); req_rd = 1; req_wr = 0;
         @(negedge clk); req_rd = 0;
         chk(cnt > 0, "pop 时记分板不该为空");
         if (cnt > 0) begin
            ridx = (ridx + 1) % CAP;
            cnt  = cnt - 1;
         end
         checks = checks + 1;
         if (rdata !== exp) begin
            errors = errors + 1;
            if (shown < 8) begin
               $display("  [FAIL] pop 数据错: 期望 %02x 实际 %02x (t=%0t)", exp, rdata, $time);
               shown = shown + 1;
            end
         end
      end
   endtask

   // 只发读请求、不比对（用于空读）
   task pop_raw;
      begin
         @(negedge clk); req_rd = 1; req_wr = 0;
         @(negedge clk); req_rd = 0;
      end
   endtask

   initial begin
      $dumpfile("/tmp/fifo_ctrl_tb.vcd");
      $dumpvars(0, fifo_ctrl_tb);
      $display("=== fifo_ctrl testbench start (CAP=%0d) ===", CAP);

      // T1 复位
      $display("[T1] 复位：head=tail=0, is_full=0, is_empty=1");
      do_reset;
      chk_flags("T1");
      chk(dut.queue_head === 11'h000 && dut.queue_tail === 11'h000, "T1 指针应归零");
      chk(rdata === 8'h00, "T1 复位后 rdata 应为 0");
      chk(is_empty === 1'b1, "T1 复位后 is_empty 应为 1");
      sec("T1");

      // T2 单字节
      $display("[T2] 单字节 push/pop");
      push(8'hA5);
      chk_flags("T2(wr1)");
      pop(8'hA5);
      chk_flags("T2(rd1)");
      sec("T2");

      // T3 顺序
      $display("[T3] 8 字节先入先出顺序");
      for (i = 0; i < 8; i = i + 1) push(8'h10 + i[7:0]);
      chk_flags("T3(wr8)");
      for (i = 0; i < 8; i = i + 1) pop(8'h10 + i[7:0]);
      chk_flags("T3(rd8)");
      sec("T3");

      // T4 同拍 push+pop
      $display("[T4] 同一拍 push 0x31 / pop");
      push(8'h30);
      @(negedge clk); req_wr = 1; req_rd = 1; wdata = 8'h31;
      @(negedge clk); req_wr = 0; req_rd = 0;
      exp_q[widx] = 8'h31; widx = (widx + 1) % CAP; cnt = cnt + 1;  // 记分板：入 0x31
      ridx = (ridx + 1) % CAP; cnt = cnt - 1;                       // 记分板：出 0x30
      chk(rdata === 8'h30, "T4 同拍读写 rdata 应为先写入的 0x30");
      chk_flags("T4");
      pop(8'h31);
      chk_flags("T4(rd)");
      sec("T4");

      // T5 写满、满时忽略写、回绕
      $display("[T5] 写满 %0d 个、满时写入应被忽略", CAP);
      for (i = 0; i < CAP; i = i + 1) push(i[7:0]);
      chk_flags("T5(full)");
      chk(is_full === 1'b1, "T5 写满后 is_full 应为 1");
      push(8'hEE);                       // 满：应为无效写
      chk_flags("T5(over)");
      chk(is_full === 1'b1, "T5 满时再写 is_full 应保持 1");
      chk(cnt == CAP, "T5 满时再写记分板不该增加");
      $display("  ... 逐个弹出 %0d 个，检查顺序", CAP);
      for (i = 0; i < CAP; i = i + 1) pop(i[7:0]);
      chk_flags("T5(drain)");
      sec("T5");

      // T5b 指针回绕 2047 -> 0
      $display("[T5b] 指针回绕（2047 -> 0）");
      push(8'hC0); pop(8'hC0);
      chk_flags("T5b");
      sec("T5b");

      // T6 空读
      $display("[T6] 空时读应被忽略");
      chk(is_empty === 1'b1, "T6 读空前 is_empty 应为 1");
      pop_raw;
      chk(is_empty === 1'b1, "T6 空读后仍应为空");
      chk_flags("T6");
      push(8'h5A); pop(8'h5A);           // 空读之后仍能正常用
      chk_flags("T6(rw)");
      sec("T6");

      // T7 运行中复位
      $display("[T7] 运行中复位");
      push(8'h11); push(8'h22); push(8'h33);
      @(negedge clk); rst = 1;
      repeat (2) @(negedge clk);
      rst = 0; @(negedge clk);
      cnt = 0; widx = 0; ridx = 0;
      chk(dut.queue_head === 11'h000 && dut.queue_tail === 11'h000, "T7 复位应清指针");
      chk_flags("T7");
      push(8'h77); pop(8'h77);
      chk_flags("T7(rw)");
      sec("T7");

      $display("=== 结束: %0d 项检查, %0d 项失败 ===", checks, errors);
      if (errors == 0) $display("RESULT: PASS");
      else begin
         $display("RESULT: FAIL (%0d)", errors);
         $display("提示：看第一个 FAIL 的上下文。fifo_ctrl.v 里 queue_head/queue_tail");
         $display("  的注释是「队首读出 queue_head / 队尾写入 queue_tail」，存储器也接成");
         $display("  addr1=queue_tail(写)、addr2=queue_head(读)，is_full 也是 head==tail+1；");
         $display("  但自增却是写加到 head、读加到 tail，正好接反。");
      end
      $finish;
   end
endmodule
