module instr_prefetch
  (
   input                 clk,
   input                 rst,
   input                 ce,          // CPU 时钟使能：0 = 冻结（但 FSM 要打回 A_TURN）

   // flush：丢弃缓冲并重定"下一次取指的地址"
   input                 flush,
   input                 flush_pc_en, // 1 = 用 flush_pc；0 = 用缓冲内部推算（停机恢复）
   input [31:0]          flush_pc,
   // "本拍是分支类控制字"（pc_branch_en，见文件头「flush 不能门 req_valid」）
   input                 branch_word,

   // 指令缓冲出口（给 instr_reg / 微码的 pref_valid 等待信号）
   output                pref_valid,
   output [31:0]         pref_data,
   input                 pref_pop,    // 取指公操作 b1：弹出一个字（mctrl_signal[12]）

   // CPU 微码的总线请求（数据访存；取指不再走这里）
   input                 cpu_want,    // = mctrl_req_valid
   input [31:0]          cpu_addr,    // = alu_res
   input [31:0]          cpu_wdata,   // = bbus
   input                 cpu_we,      // = mctrl_req_we
   input [3:0]           cpu_byte_en, // = mctrl_req_byte_en
   output                cpu_done,    // 只在本主机的事务真正完成那一拍为 1

   // 总线主机口（原样接 cpu 的 req_*）
   output                req_valid,
   output                req_we,
   output [31:0]         req_addr,
   output [31:0]         req_wdata,
   output [3:0]          req_byte_en,
   input                 req_ready,   // 只在 A_TURN 出栈时用（寄存器采样，见文件头 ①）
   input                 req_done,
   input [31:0]          req_rdata
   );

   /* 仲裁状态 */
   localparam A_IDLE = 2'd0,   // 选主（CPU 优先）
              A_CPU  = 2'd1,   // 微码事务在飞
              A_PF   = 2'd2,   // 预取事务在飞
              A_TURN = 2'd3;   // valid 低一拍，让 slice 回 S_IDLE

   reg [1:0] state;

   /* 指令缓冲（深度 1） */
   reg [31:0] buf_data;
   reg [31:0] buf_pc;        // 这个字对应的地址（flush 定锚点用）
   reg        buf_valid;

   // 下一次要取的地址。**只在事务完成时 +4**（不是发起时）：
   //   在途事务被中止（停机 / flush 后作废）时 pf_pc 仍指向那个没取到的字，
   //   恢复后自动重取 —— 不会跳字。
   reg [31:0] pf_pc;
   reg        pf_cancel;     // 在途事务取回来的字作废（flush 发生在它飞行途中）

   wire pf_want = (!buf_valid) || pref_pop;

   wire pf_issue_ok = !branch_word;

   // CPU 优先；finish 一笔再选下一笔
   wire sel_cpu = (state == A_CPU) || ((state == A_IDLE) && cpu_want);

   // ① A_IDLE 里组合抬起 valid。CPU 的访存请求不受 branch_word 影响（带
   //    pc_branch_en 的控制字都不带 req_valid）；预取则要等非分支字。
   wire idle_issue = (state == A_IDLE) && (cpu_want || (pf_want && pf_issue_ok));

   assign req_valid    = ce & ~rst & ((state == A_CPU) || (state == A_PF) || idle_issue);
   assign req_addr     = sel_cpu ? cpu_addr  : pf_pc;
   assign req_wdata    = cpu_wdata;
   assign req_we       = sel_cpu ? cpu_we    : 1'b0;
   assign req_byte_en  = sel_cpu ? cpu_byte_en : 4'hF;   // 取指恒为整字读

   assign cpu_done     = (state == A_CPU) && req_done;
   assign pref_valid   = buf_valid;
   assign pref_data    = buf_data;

   /* 状态机 */
   always @(posedge clk) begin
      if (rst) begin
         // 复位后先走 A_TURN：保证第一笔请求等到 slice 真的 ready（复位可能把
         //   在飞事务打断、slice 还停在 S_REQ/S_DONE，见 A_TURN 那段的说明）。
         state     <= A_TURN;
         buf_data  <= 32'h0;
         buf_pc    <= 32'h0;
         buf_valid <= 1'b0;
         pf_pc     <= 32'h0;
         pf_cancel <= 1'b0;
      end
      // ② 停机：强制回 A_TURN。恢复后保证有整整一拍 valid=0（见文件头 ②）
      else if (!ce) begin
         state <= A_TURN;
      end
      // flush：清缓冲 + 重定锚点。在途事务交给 pf_cancel 收尾（见文件头 ③）
      else if (flush) begin
         buf_valid <= 1'b0;
         pf_pc     <= flush_pc_en ? flush_pc
                                  : (buf_valid ? buf_pc : pf_pc);
         pf_cancel <= (state == A_PF) && !req_done;
         if ((state == A_PF) && req_done)
           state <= A_TURN;
      end
      else begin
         // 弹出：IR 真正被写的那一拍（cpu 的 pref_pop = ir_we，见那边注释）。
         //   先写清位、再走状态机 —— 同一拍若正好有一笔取指完成，**完成优先**
         //   （非阻塞赋值后写覆盖先写），这样深度 1 的缓冲不会丢新字。
         if (pref_pop && buf_valid)
           buf_valid <= 1'b0;

         case (state)
            A_IDLE: begin
               if (cpu_want)                    state <= A_CPU;
               else if (pf_want && pf_issue_ok) state <= A_PF;
            end

            A_CPU: if (req_done)  state <= A_TURN;

            A_PF: if (req_done) begin
               if (!pf_cancel) begin
                  buf_data  <= req_rdata;
                  buf_pc    <= pf_pc;
                  buf_valid <= 1'b1;
                  pf_pc     <= pf_pc + 32'd4;
               end
               pf_cancel <= 1'b0;
               state     <= A_TURN;
            end

            A_TURN: if (req_ready) state <= A_IDLE;

            default: state <= A_IDLE;
         endcase
      end
   end

endmodule
