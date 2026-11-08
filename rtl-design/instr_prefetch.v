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
//      改为靠不变量：**A_IDLE 一定紧跟在 A_TURN 之后**，而 A_TURN 整整一拍
//      valid=0 → slice 最迟在 A_TURN 结束的 posedge 回到 S_IDLE。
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
   input                 req_done,
   input [31:0]          req_rdata,
   output                bus_is_pref  // 当前这笔事务是取指预取（给 DM 的 watchpoint 排除）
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

   // CPU 优先；finish 一笔再选下一笔
   wire sel_cpu = (state == A_CPU) || ((state == A_IDLE) && cpu_want);

   // ① A_IDLE 里组合抬起 valid。flush 那一拍不发（锚点还没生效）
   wire idle_issue = (state == A_IDLE) && !flush && (cpu_want || pf_want);

   assign req_valid    = ce & ((state == A_CPU) || (state == A_PF) || idle_issue);
   assign req_addr     = sel_cpu ? cpu_addr  : pf_pc;
   assign req_wdata    = cpu_wdata;
   assign req_we       = sel_cpu ? cpu_we    : 1'b0;
   assign req_byte_en  = sel_cpu ? cpu_byte_en : 4'hF;   // 取指恒为整字读

   assign cpu_done     = (state == A_CPU) && req_done;
   assign pref_valid   = buf_valid;
   assign pref_data    = buf_data;
   assign bus_is_pref  = req_valid && ((state == A_PF) ||
                                      ((state == A_IDLE) && pf_want && !cpu_want));

   //========================================================================
   // 状态机
   //========================================================================
   always @(posedge clk) begin
      if (rst) begin
         state     <= A_IDLE;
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
         // 弹出：微码把缓冲里的字搬进 IR 的下一拍（cpu 的 pref_pop = mpc==2）。
         //   先写清位、再走状态机 —— 同一拍若正好有一笔取指完成，**完成优先**
         //   （非阻塞赋值后写覆盖先写），这样深度 1 的缓冲不会丢新字。
         if (pref_pop && buf_valid)
           buf_valid <= 1'b0;

         case (state)
            A_IDLE: begin
               if (cpu_want)      state <= A_CPU;
               else if (pf_want)  state <= A_PF;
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

            A_TURN: state <= A_IDLE;

            default: state <= A_IDLE;
         endcase
      end
   end

endmodule
