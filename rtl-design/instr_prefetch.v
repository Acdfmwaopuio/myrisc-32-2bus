//=============================================================================
// instr_prefetch.v -- 取指预取引擎 + 单条指令缓冲 + 主机口仲裁（2026-11）
//
// 为什么要有它（实测依据）
// -----------------------
//   改之前一条指令的取指公操作是 8 拍（`build/autotest.vcd` 逐拍可查）：
//        b0 等 ready 1 拍 / b1 事务 5 拍 / b2 撤 valid 1 拍 / b3 pc+=4 1 拍
//   其中只有 5 拍是真总线事务，**另外 3 拍 + 整条指令体期间总线是空的**。
//   单微步指令实测 9.00 CPI（`build/autotest.log`），取指占 69%。
//
//   本模块把取指从微码里搬出来：后台自己发"取下一字"的事务填一根**单条指令
//   缓冲**，微码的取指公操作退化成"等缓冲有字 → 搬进 IR"，3 个字。总线于是
//   几乎不再空闲，稳态 CPI ≈ 6（事务 5 拍 + 握手 1 拍）。
//
// 缓冲深度为什么是 1
// ------------------
//   总线 6 拍/条、CPU 吃一条 4 拍 —— 瓶颈是总线，**深度大于 1 不提高吞吐**，
//   只会让 taken 分支时丢弃的字数变多（深度 D → 每个 taken 分支浪费 D 个取指）。
//   1 项就够把总线喂满，靠的是下面那条信用规则：
//       pf_want = !buf_valid || pref_pop
//   "本拍正好在弹出" 就允许立刻发起下一次取指 —— 新字要 5 拍后才写回，那时
//   缓冲早已空出来，不会覆盖。没有这条规则，深度 1 会在每条指令之间掉 2~3 拍
//   总线空闲，等于白干。
//
// 与总线协议的对接（⚠ 三处容易写错的地方，逐条给出理由）
// ------------------------------------------------------
//   ① **不能在 A_IDLE 里用 req_ready 门控 req_valid**。bus_reg_slice 的
//      u_req_ready = (S_IDLE) || (S_DONE && !u_req_valid)，它依赖 u_req_valid；
//      再让 valid 依赖 ready 就是组合环，S_DONE 里没有稳定解。
//      所以 A_IDLE 只看不变量：**A_IDLE 一定紧跟在 A_TURN 之后**，而 A_TURN
//      整整一拍 valid=0 → slice 最迟在 A_TURN 结束的 posedge 回到 S_IDLE。
//      ⚠ 但 req_ready **不是不用**：它门的是 **A_TURN 出栈**（`A_TURN: if
//        (req_ready) state <= A_IDLE;`）—— 那是打在状态寄存器上的**采样**，
//        不成环，而且能兜住"停机打断在飞事务、恢复时 slice 还没排空"这种
//        A_TURN 一拍不够用的情况（2026-11-09 补）。
//   ② **停机（ce=0）时必须把 state 打回 A_TURN**（不是 A_IDLE）：ce=0 期间
//      valid 被门成 0，被中止的事务可能让 slice 还停在 S_DONE；恢复后先给一整拍
//      valid=0 让它回 S_IDLE，否则会撞上"上一笔的 done 被当成本次完成"。
//   ③ **在途事务不能中止**（ram_win_adapter 没有 abort）。flush 时用 pf_cancel
//      标记"这笔取回来的字作废"，等它自己收尾；pf_pc 在 flush 那拍已经指向
//      新目标，所以丢掉的那个字会被重新取一次。
//
// 时序（一个事务）
// ---------------
//   A_IDLE（valid 抬起）→ A_CPU/A_PF（valid 保持，等 done）→ A_TURN（valid 低 1 拍）
//   共 6 拍，与原来微码 b1+b2 的两笔节奏完全一致，不额外引入握手开销。
//
// ⚠ 门控 req_valid 的信号必须是**短的**（2026-11-09 踩过）
// --------------------------------------------------------
//   "能不能发起下一笔取指"曾经用 `flush` 来门（flush = 分支真发生了 /
//   SET_PC / 停机恢复）。但 flush 组合自 ALU 的 flag（pc_branch），于是
//       ALU → flush → req_valid → h0 mux → bus_reg_slice.u_req_ready
//           → {调试状态口 dbg_val, 微码等待信号}
//   变成一条 62 级等效的锥（改前最差 26 级），post-place fmax 从 42.42 掉到
//   15.65 MHz。现在改成用 `branch_word`（= pc_branch_en，控制字的一位）门**预取**，
//   并把 DM 的 watchpoint/调试状态口从"仲裁后的 req_*"改回"微码侧 mctrl_req_*"，
//   两个长锥都断掉。
//
// 语义边界
// --------
//   * 预取地址**只做顺序 +4**，不跨分支取：分支/中断/iret/SET_PC 由 flush 重新
//     定锚点；条件分支不跳时不 flush（缓冲里正是 fall-through，零浪费）。
//   * 预取会把"下一条地址"的读**提前**。RAM 读无副作用；从 MMIO 取指本来就不
//     支持（程序只住 RAM/SDRAM，两者 bit31 都是 0），文档里已写明。
//   * 停机期间 DM 可能写内存 → 缓冲里的字会过时。**ce 的 0→1 沿一律 flush**，
//     所以不需要新增 DM→CPU 的"我写了内存"侧带。
//=============================================================================
module instr_prefetch
  (
   input                 clk,
   input                 rst,
   input                 ce,          // CPU 时钟使能：0 = 冻结（但 FSM 要打回 A_TURN）

   // ---- flush：丢弃缓冲并重定"下一次取指的地址" ----
   input                 flush,
   input                 flush_pc_en, // 1 = 用 flush_pc；0 = 用缓冲内部推算（停机恢复）
   input [31:0]          flush_pc,
   // ---- "本拍是分支类控制字"（pc_branch_en，见文件头「flush 不能门 req_valid」）----
   input                 branch_word,

   // ---- 指令缓冲出口（给 instr_reg / 微码的 pref_valid 等待信号）----
   output                pref_valid,
   output [31:0]         pref_data,
   input                 pref_pop,    // 取指公操作 b1：弹出一个字（mctrl_signal[12]）

   // ---- CPU 微码的总线请求（数据访存；取指不再走这里）----
   input                 cpu_want,    // = mctrl_req_valid
   input [31:0]          cpu_addr,    // = alu_res
   input [31:0]          cpu_wdata,   // = bbus
   input                 cpu_we,      // = mctrl_req_we
   input [3:0]           cpu_byte_en, // = mctrl_req_byte_en
   output                cpu_done,    // 只在本主机的事务真正完成那一拍为 1

   // ---- 总线主机口（原样接 cpu 的 req_*）----
   output                req_valid,
   output                req_we,
   output [31:0]         req_addr,
   output [31:0]         req_wdata,
   output [3:0]          req_byte_en,
   input                 req_ready,   // 只在 A_TURN 出栈时用（寄存器采样，见文件头 ①）
   input                 req_done,
   input [31:0]          req_rdata
   );

   //========================================================================
   // 仲裁状态
   //========================================================================
   localparam A_IDLE = 2'd0,   // 选主（CPU 优先）
              A_CPU  = 2'd1,   // 微码事务在飞
              A_PF   = 2'd2,   // 预取事务在飞
              A_TURN = 2'd3;   // valid 低一拍，让 slice 回 S_IDLE

   reg [1:0] state;

   //========================================================================
   // 指令缓冲（深度 1）
   //========================================================================
   reg [31:0] buf_data;
   reg [31:0] buf_pc;        // 这个字对应的地址（flush 定锚点用）
   reg        buf_valid;

   // 下一次要取的地址。**只在事务完成时 +4**（不是发起时）：
   //   在途事务被中止（停机 / flush 后作废）时 pf_pc 仍指向那个没取到的字，
   //   恢复后自动重取 —— 不会跳字。
   reg [31:0] pf_pc;
   reg        pf_cancel;     // 在途事务取回来的字作废（flush 发生在它飞行途中）

   //========================================================================
   // 请求意图
   //========================================================================
   // 信用规则：缓冲空 → 要取；本拍正好在弹出 → 也可以取（见文件头）
   wire pf_want = (!buf_valid) || pref_pop;

   // 分支类控制字期间**不发起新的预取**：这类字会在本拍末尾改 PC（分支/跳转/
   //   iret/中断强制字/取指公操作的 end_instruct 都带 pc_branch_en）。
   //   ⚠ 这里**不能**用 flush 来门（更不能用它门 req_valid）：flush 组合自 ALU
   //     的 flag（pc_branch = branch_signs[...]），会连成
   //       ALU → flush → req_valid → 总线协议 → {调试状态口, 微码等待信号}
   //     一条超长锥。2026-11-09 实测：`scripts/rtl_path_depth.py` 报 **62 级等效**
   //     （改前最差 26 级），post-place fmax 42.42 → **15.65 MHz**。
   //     pc_branch_en 只是控制字的一位（rst/intr_q/mcode_q 的 2:1 mux），
   //     短得多；而且"分支字期间不预取"这个条件比"分支真发生了才不预取"更宽、
   //     更安全（not-taken 时白等 1 拍，对 6 拍/条的总线节奏没有影响）。
   wire pf_issue_ok = !branch_word;

   // CPU 优先；finish 一笔再选下一笔
   wire sel_cpu = (state == A_CPU) || ((state == A_IDLE) && cpu_want);

   // ① A_IDLE 里组合抬起 valid。CPU 的访存请求不受 branch_word 影响（带
   //    pc_branch_en 的控制字都不带 req_valid）；预取则要等非分支字。
   wire idle_issue = (state == A_IDLE) && (cpu_want || (pf_want && pf_issue_ok));

   //  ⚠ 必须 `& ~rst`：复位期间（含 DM 的 CPU RESET，那个 rst 会持续十几拍）
   //    若 issuance 照发，事务会被 slice 收下、但本模块的 FSM 被 rst 按在 A_IDLE，
   //    没有人去收它的 done；复位一撤就把那个**过期的 done** 当成本次的完成，
   //    把垃圾写进指令缓冲 —— 实测症状：RESET 之后第一条指令取回 0，
   //    寄存器写不出来（dbg-tb 的 [38] gpio 没变 1）。
   assign req_valid    = ce & ~rst & ((state == A_CPU) || (state == A_PF) || idle_issue);
   assign req_addr     = sel_cpu ? cpu_addr  : pf_pc;
   assign req_wdata    = cpu_wdata;
   assign req_we       = sel_cpu ? cpu_we    : 1'b0;
   assign req_byte_en  = sel_cpu ? cpu_byte_en : 4'hF;   // 取指恒为整字读

   assign cpu_done     = (state == A_CPU) && req_done;
   assign pref_valid   = buf_valid;
   assign pref_data    = buf_data;

   //========================================================================
   // 状态机
   //========================================================================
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

            // 出栈前必须**看到从机 ready**：正常路径上 slice 在 A_TURN 那拍就回
            //   S_IDLE，同拍采到 1、下一拍进 A_IDLE（节奏不变，仍是 6 拍/条）；
            //   停机恢复 / 被中止的事务还没排空时 ready=0，就留在 A_TURN 等，
            //   永不违反"valid 只在 ready 时抬"这条握手规则。
            A_TURN: if (req_ready) state <= A_IDLE;

            default: state <= A_IDLE;
         endcase
      end
   end

endmodule
