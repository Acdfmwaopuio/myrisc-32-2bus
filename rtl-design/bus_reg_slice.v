//=============================================================================
// bus_reg_slice.v -- 握手总线的**对称寄存器片**（1 级流水）
//
// 为什么需要它（而不是"给返回信号加个触发器"）
// ---------------------------------------------------------------------------
//   想切断"设备读 mux → 主机"那条组合通路时，**不能只把 ready/done/rdata 打一拍**。
//   本协议有两个隐式契约（写在 dma_ctrl.v 的「握手契约」和 agent/握手总线协议.md）：
//
//     ① `req_done` 是**电平**，一直保持到主机撤 `req_valid`。所以两台事务之间
//        必须撤一下 valid，让从机回 IDLE —— 否则下一笔看到的 done 还是上一笔的。
//        主机靠"**撤 valid → 等 req_ready**"来保证这件事，而这**要求 ready 是
//        组合的**：一旦 ready 也被打拍，主机看到的是过期的 ready=1，会以为从机
//        空闲、抬了 valid，结果把上一笔的完成当成本次完成，**静默读到旧数据**。
//
//     ② 北桥的 decide_resp 对"未译码/违规"会**伪造** done=1 + rdata=0。组合路径下
//        无害；done 一被寄存，主机就可能在一个"当前没有设备"的拍采到它。
//
//   所以正确做法是**整条事务缓冲一拍**，而不是单向打拍：
//       前推：valid / we / addr / wdata / byte_en   一起延后
//       回推：ready / done / rdata / nodev / viol   一起延后
//   这就是本模块。实测见 agent/握手总线协议.md 的「陷阱」一节：
//   单向打拍两个变体都会让 run_mem.sh 挂（lb 静默读到 0），本模块不会。
//
// 状态机
// ---------------------------------------------------------------------------
//   S_IDLE : 没有在飞的事务。u_req_ready=1，可以收新请求。
//            ⚠ 收下的同时**立刻看一眼 d_req_ready**：从机空闲就直发 S_REQ，
//            忙才进 S_HOLD。见下「为什么 S_HOLD 不再是无条件的一拍」。
//   S_HOLD : 请求已锁存，等从机 ready。这一步**只在从机真的忙时才走**：
//            从机可能还在上一笔的 S_DONE 里（它的 done 是电平，"撤 valid"之后
//            还要一拍才回 IDLE），此时冲进去发 valid 就是上面说的坑 ①。
//   S_REQ  : 向从机发 valid，等 done。
//   S_DONE : 从机完成，把 done/rdata 保持给主机，等主机撤 valid。
//
// 为什么 S_HOLD 不再是无条件的一拍（2026-10-09）
// ---------------------------------------------------------------------------
//   原版每次都 S_IDLE→S_HOLD→S_REQ，白烧一拍。但那一拍**本来就多余**：
//   本模块是这一根主机口上唯一的主，事务之间串行 —— S_HOLD 里从机忙，只可能
//   是上一笔还没在它内部收尾。而"上一笔收尾"这件事，从机的 req_ready 已经
//   如实报出来了。所以在 S_IDLE 直接采一次 d_req_ready 就能两分：
//     忙 → S_HOLD（原语义，不多不少）；闲 → 直发。
//   ⚠ 这一步**不引入任何新前提**：S_HOLD 至今是在 d_req_valid=0 的情况下等
//     d_req_ready 的，也就是说"ready 必须与 valid 无关"这条约束**现在就已经
//     成立**了，否则本模块从来就跑不通。在 S_IDLE（valid 同样为 0）采样，
//     要求完全一样。
//
// 为什么 u_req_ready 在 S_DONE 里就抬起来（同日）
// ---------------------------------------------------------------------------
//   原版 ready = (state==S_IDLE)：主机撤 valid 之后，本模块要先回 S_IDLE，
//   ready 才抬 —— 主机白等一拍。但"主机已撤 valid"这一个条件在 S_DONE 里
//   就足以判定本模块即将回 IDLE（下一步就是 S_IDLE，没有任何别的出口），
//   所以那一刻就可以放行。主机在**撤 valid 的同一拍**看到 ready，下一拍照
//   常抬新 valid，而本模块也正好在那一拍照常进 S_IDLE —— 严丝合缝。
//   合并之后本模块只比"不加片子"多 2 拍（前推锁存 1 拍 + 回推锁存 1 拍），
//   已经是一级流水寄存器的下界，再省就得在地址通路上插 2:1 mux 做旁路，
//   而地址正是我们要切的那条关键路径，**不划算**。
//
// 时序（对齐读，"发 valid 当拍 done"的单周期从机）
// ---------------------------------------------------------------------------
//   主机抬 valid → 3 拍后主机看到 done。
//   （旧版 4 拍，放宽 ready 再省 1 拍 → 见上）
//
// 旁路信号 nodev/viol
// ---------------------------------------------------------------------------
//   北桥的 h0_nodev / h0_viol 是"这一笔地址没命中设备 / 撞了 DMA 的设备"，
//   combinational 且由 req_valid 门控（north_bridge_v2.v:382-383）。DM 在
//   看到 req_done 的那一拍同时采它们（tops/dbg/dbg.v:301-303），所以本模块
//   必须把它们和 done/rdata **同一拍锁存**，否则 DM 拿到的对不上号。
//   h1（DMA）没有这两个旁路，接常量即可。
//=============================================================================
module bus_reg_slice #(
   parameter AW = 32,
   parameter DW = 32,
   parameter BW = 4
)(
   input               clk, rst,

   // ---- 上游（主机）：CPU / DM / DMA ----
   input               u_req_valid,
   input               u_req_we,
   input  [AW-1:0]     u_req_addr,
   input  [DW-1:0]     u_req_wdata,
   input  [BW-1:0]     u_req_byte_en,
   output              u_req_ready,
   output              u_req_done,
   output [DW-1:0]     u_req_rdata,
   output              u_req_nodev,
   output              u_req_viol,

   // ---- 下游（从机）：北桥的一个主机口 ----
   output              d_req_valid,
   output              d_req_we,
   output [AW-1:0]     d_req_addr,
   output [DW-1:0]     d_req_wdata,
   output [BW-1:0]     d_req_byte_en,
   input               d_req_ready,
   input               d_req_done,
   input  [DW-1:0]     d_req_rdata,
   input               d_req_nodev,
   input               d_req_viol
);

   localparam S_IDLE = 2'd0,
              S_HOLD = 2'd1,
              S_REQ  = 2'd2,
              S_DONE = 2'd3;

   reg [1:0]    state = S_IDLE;

   // 锁存的请求（前推侧）
   reg [AW-1:0] a_r;
   reg [DW-1:0] w_r;
   reg          we_r;
   reg [BW-1:0] ben_r;

   // 锁存的响应（回推侧）
   reg [DW-1:0] rdata_r;
   reg          nodev_r, viol_r;

   // ---- 上游看到的 ----
   // S_DONE 里主机一撤 valid 就放行：本模块下一步必回 S_IDLE，没有别的出口，
   // 所以这一刻的 ready 不是"过期值"，主机也是等到撤完 valid 才来等 ready 的。
   // ⚠ 与 u_req_valid 有关，但 u_req_valid 在两侧主机里都是**寄存器**
   //   （CPU 是微码字位 mctrl_signal[17]，DM 是 bstate==BS_WAIT），不成环。
   assign u_req_ready = (state == S_IDLE) || ((state == S_DONE) && !u_req_valid);
   assign u_req_done  = (state == S_DONE);
   assign u_req_rdata = rdata_r;
   assign u_req_nodev = nodev_r;
   assign u_req_viol  = viol_r;

   // ---- 下游看到的 ----
   assign d_req_valid   = (state == S_REQ);
   assign d_req_we      = we_r;
   assign d_req_addr    = a_r;
   assign d_req_wdata   = w_r;
   assign d_req_byte_en = ben_r;

   always @(posedge clk)
     if (rst) begin
        state   <= S_IDLE;
        a_r     <= {AW{1'b0}};
        w_r     <= {DW{1'b0}};
        we_r    <= 1'b0;
        ben_r   <= {BW{1'b0}};
        rdata_r <= {DW{1'b0}};
        nodev_r <= 1'b0;
        viol_r  <= 1'b0;
     end else
       case (state)
          // 主机抬 valid（此刻 u_req_ready=1）→ 锁存请求。
          // 顺便看一眼从机忙不忙：闲着就直接发，忙才去 S_HOLD 等（省一拍）。
          S_IDLE: if (u_req_valid) begin
             a_r   <= u_req_addr;
             w_r   <= u_req_wdata;
             we_r  <= u_req_we;
             ben_r <= u_req_byte_en;
             state <= d_req_ready ? S_REQ : S_HOLD;
          end

          // ⚠ 等从机 ready 才发 valid —— 从机可能还在上一笔的 S_DONE 里。
          //   这一步是"对称寄存器片"和"单向打拍"的分水岭。
          //   （单周期/空闲从机会在 S_IDLE 里被上面那次采样直接放过去，不进这里。）
          S_HOLD: if (d_req_ready) state <= S_REQ;

          // 发 valid，等 done。done 一到就把 rdata/nodev/viol 一起锁下来，
          // 保证主机在 S_DONE 看到它们时是**同一笔**的。
          S_REQ: if (d_req_done) begin
             rdata_r <= d_req_rdata;
             nodev_r <= d_req_nodev;
             viol_r  <= d_req_viol;
             state   <= S_DONE;
          end

          // 等主机撤 valid（协议要求）才回 IDLE，否则下一笔会看到上一笔的电平
          S_DONE: if (!u_req_valid) state <= S_IDLE;

          default: state <= S_IDLE;
       endcase

endmodule
