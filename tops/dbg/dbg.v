//=============================================================================
// dbg.v —— 片上硬件调试模块（DM）
//
// 定位
// ----
//   把 tops/uart-mem 那个"UART 控内存"原型提拔成 SoC 内部的一个**第二总线主机**，
//   并补上"让 CPU 停住 / 单步 / 读改写状态 / 下断点"的能力。本模块做四件事：
//     1. 收/发带校验和的 UART 帧（链路层）
//     2. 以握手总线主机的身份读写内存（总线层）
//     3. 控制 CPU 的执行（时钟使能 / 复位 / 步进 / 断点）
//     4. 通过**侧带口**读 CPU 状态、写通用寄存器与 PC（不占总线）
//   不做：微码写入、trace —— 那是 P4/P5 的事。
//
// P3 的两处大改（对应 doc §3.1b / §3.4 / §3.5 / §3.7）
// ---------------------------------------------------
//   * **停机从"掐时钟"改成"时钟使能"**：本模块不再输出被门控的时钟，而是输出
//     `cpu_ce`（1 = CPU 走一拍）。于是 DM 与 CPU **同一个 clk 域**，
//     断点比较器、状态采样全都不是跨域 —— 这是先做 P3.0 再做好后面几步的理由。
//   * **停机点统一钉在 `mc_mpc == 4`**：那是取指公操作的最后一行，展开后
//     **不含 `req_valid`**（总线上那一拍是闲的），而且 oem.hex 里所有指令入口都
//     ≥ 5，所以它只在指令边界出现。断点 / STEP_INST / RUN_UNTIL 三者因此收敛到
//     同一个"PC 指向即将执行的指令、总线干净"的状态。
//
//   帧格式（与 tops/uart-mem 完全一致，小端）
//   ----------------------------------------
//   请求 10 字节： op(1) | addr(4) | data(4) | sum(1)
//   响应  6 字节： status(1) | data(4) | sum(1)
//   sum = 帧内除 sum 自身以外所有字节之和 & 0xFF
//   帧首收到不属于已知 op 集合的字节就丢掉、留在帧首（重同步）。
//
//   命令集（P3 之后）
//   ---------------
//   0x00 PING      data = 0x0011_4514
//   0x01 ID        data = {caps[15:0], ver_major, ver_minor}
//   0x02 STAT      data = 状态字（见 status_word）
//   0x03 DMCFG     addr = 运行看门狗上限（0 = 关），data = 0
//   0x04 CON       data = {丢弃计数[15:0], 7'h0, pending, 字符[7:0]}（见下）
//   0x10 LB        data = {24'h0, mem[addr]}
//   0x11 RREG      addr = 状态索引（见 doc §3.4），data = 该状态字
//   0x20 SB        data = {24'h0, 写入的那个字节}
//   0x21 WREG      addr = 寄存器索引 0..15，data = 值（写后回读）
//   0x30 HALT      flags[0]=1 → 同步停机（跑到下一个 mpc==4）
//   0x31 RESUME    flags[0]=1 → 连从机一起复位（等价 0x32 flags=1）
//   0x32 RESET     flags[0]=1 → 连从机一起复位
//   0x33 SETPC     addr = 新 PC（同时复位微码时序）
//   0x34 STEP      addr = 条数/拍数，data[1:0] = 粒度 0=cycle 1=micro 2=inst
//   0x35 RUNTO     addr = 目标地址，data[1:0] = 断点槽；跑到它命中
//   0x40 BURST_W   addr=基址、data=长度；随后连续 len 个字节
//   0x41 BURST_R   addr=基址、data=长度；头 6 字节 + len 字节载荷 + {status,sum}
//   0x42 REGDMP    addr=起始索引、data=字数；头 + cnt*4 字节 + {status,sum}
//   0x50 BPSET     addr = 比较地址，data = {type[7:0], flags[7:0], slot[15:0]}
//   0x51 BPCLR     data = slot
//   0x52 BPCTL     addr = slot → 控制字
//   0x53 BPADDR    addr = slot → 比较地址
//
//   调试控制台（P3.5，doc §3.8）—— 程序 -> 主机方向的字符输出
//   ---------------------------------------------------------
//   软件执行 `csrrw r0, rs, r0, 15` 把 R[rs] 的低 8 位写进 **CSR 15**；CPU 不为
//   这个号做任何事，只是把指令侧 CSR 写的三根线（csr_we / csr_sel / csr_d）
//   引到本模块，本模块判"号 == 15 且写脉冲的上升沿"就捞走这个字符。
//   软件用 `csrr rd, r0, 15` 读 bit0 作为反压：1 = 上一个字符已被主机取走。
//
//   * **没有 FIFO**：只有一个字节的暂存 + 一个 pending 位。主机用 0x04 CON 把
//     字符取走；取走前程序若不等 ready 再写，新字符会覆盖旧的并计入"丢弃计数"。
//   * `con_ready` 的语义：**主机在看着的时候**（最近 ~150ms 内发过 CON）才等于
//     `!pending`；没人看的时候恒 1 —— 这样上电自跑的程序不会被没人读的控制台
//     拖慢（字符直接丢，计数）。软件侧再有一道有界等待兜底（见 dbg_con.s）。
//   * CON 是**读清**（非幂等）的：响应回出去的同时 pending 被清。主机**不要重传**
//     它 —— 丢一帧就丢一个字符，这对调试输出是可接受的（与其它命令的"整笔重发"
//     规矩不同，见 dbg_host.py 的 con_read）。
//   * CON 不碰总线，所以 CPU 跑着（哪怕正卡在 `dbg_putc` 里等 ready）也能答。
//
//   状态码：00 OK / 01 SUM_ERR / 02 BAD_OP / 03 TMO / 04 BAD_ADDR / 05 NOT_HALT
//           06 OWN / 07 RDONLY / 08 RUN_TMO / 09 ABORT
//           **0x80 = 异步事件帧**（断点命中/看门狗/打断主动上报，见下）
//
//   异步事件：`status >= 0x80` 表示"这是事件不是响应"。主机只需记住
//   "任何 status>=0x80 的帧都是事件"，就不需要给帧加序号。现有状态码全在
//   0x00-0x09，两个集合不重叠。DM 只在空闲（P_WAIT 且帧收齐前）发事件，
//   信息同时也在 STAT 里，轮询永远拿得到。
//
// 安全规则
// --------
//   * 所有碰总线的命令都要求 `debug_stop == 1`（否则回 ST_NOT_HALT）。
//   * 地址**不自己判**"已分配"，交给北桥（见原注释）。
//   * 帧收了一半超时就静默丢弃；流式块中途超时必须回 ST_TMO。
//   * **运行期间的字节 = 打断**：`frame_rx_en` 在 rm != STOP 时为 0，
//     所以那些字节不会被当成帧首，而 `rx_valid` 直接中止本次运行（Ctrl-C）。
//=============================================================================
`timescale 1ns/1ps
module dbg
  #(
    parameter [15:0] RELOAD     = 16'd116,
    parameter [15:0] TMO_FRAME_BITS = 16'd16,
    parameter [15:0] TMO_BURST_BITS = 16'd1600,
    parameter [7:0]  RST_CYCLES = 8'd16
    )
  (
    input  clk,
    input  rst,

    input  uart_rx,
    output uart_tx,

    // 执行控制
    output wire        debug_stop,   // 1 = CPU 冻结（给主机口 mux 用）
    output reg         cpu_rst,      // 1 = CPU 复位
    output wire        cpu_ce,       // CPU 时钟使能（1 = 走一拍）

    // 握手总线主机口
    output wire        req_valid,
    output wire        req_we,
    output wire [31:0] req_addr,
    output wire [31:0] req_wdata,
    output wire [3:0]  req_byte_en,
    input              req_ready,
    input              req_done,
    input       [31:0] req_rdata,
    input              req_nodev,
    input              req_viol,

    // ---- CPU 侧带口（DM 与 CPU 同一个 clk，无跨域）----
    output reg  [7:0]  dbg_idx,      // 状态索引
    input       [31:0] dbg_state,    // 状态值（组合）
    input       [11:0] dbg_mpc,      // 微地址（断点/步进比较用）
    input       [31:0] dbg_past_pc,  // 当前指令地址（PC 断点比较用）
    // CPU 的总线请求（watchpoint 比较用）
    input              cpu_req_valid,
    input              cpu_req_we,
    input       [31:0] cpu_req_addr,
    input       [31:0] cpu_req_wdata,
    // 当前这笔总线事务是**取指预取**（2026-11）：CPU 后台取指令也走同一个主机口，
    //   watchpoint 必须把它排除，否则"程序读了 Y"会被预取的顺序读误触发。
    input              cpu_req_is_pref,
    // 写口：单拍脉冲
    output reg         dbg_rf_we,
    output reg  [3:0]  dbg_rf_wa,
    output reg  [31:0] dbg_rf_wd,
    output reg         dbg_pc_we,
    output reg  [31:0] dbg_pc_val,
    output reg         dbg_mcrst,    // 复位微码时序
    // DM 正在读寄存器堆：这一拍把 regf 端口 A 的地址让给 dbg_idx。
    // **不能用 debug_stop**：RREG 允许在 CPU 跑着的时候发（doc §3.4 的 PC 采样器）。
    output wire        dbg_rf_re,

    // CSR 侧带：DM 直接读写 CSR（地址窗 0x20-0x2F = CSR 0-15）。
    //   dbg_csr_re：DM 正在取 CSR 值。cpu 用它选 dbg_val 的 CSR 分支。
    //     **不能只看 dbg_idx 的窗口** —— 必须同时限定在下面那几个 pst 状态里
    //     （和 dbg_rf_re 同一套理由）：否则 dbg_idx 停在 0x2x 时，别的状态会
    //     读到 CSR 而不是它该读的那一项。
    //     ⚠ 从 2026-10-11 起它**不再**参与 CPU 的 csr_sel —— 那会让 dm.pst 组合
    //       地进 CPU 数据通路，长出 DM→CPU→DM 的最长锥（见 cpu 的 csr_decode）。
    //   dbg_csr_we：单拍写脉冲。⚠ 它**不进 cpu_ce**（见 soc_v2.v 与 cpu 的
    //     ctx_r），所以停机期间写一个 CSR 只动那一个寄存器，mpc 一概不动。
    output wire        dbg_csr_re,
    output reg         dbg_csr_we,
    output reg  [31:0] dbg_csr_wd,

    // ---- 调试控制台（P3.5）：CSR 15 的写侧带 + ready 位 ----
    //   csr_iwe/iidx/iwd 是 CPU 指令侧 CSR 写的那三根线（csr_we/csr_sel/csr_d）。
    //   号是不是 15 在这里判（不在 CPU 判 —— 免得"什么号算控制台"出现两份真相）。
    //   con_ready 是给 CPU 读 CSR 15 用的：1 = 上一个字符已被主机取走。
    input  wire        csr_iwe,
    input  wire [11:0] csr_iidx,
    input  wire [7:0]  csr_iwd,
    output wire        con_ready
   );

   //========================================================================
   // 命令 / 状态码
   //========================================================================
   localparam [7:0] OP_PING   = 8'h00,
                    OP_ID     = 8'h01,
                    OP_STAT   = 8'h02,
                    OP_DMCFG  = 8'h03,
                    OP_LB     = 8'h10,
                    OP_RREG   = 8'h11,
                    OP_SB     = 8'h20,
                    OP_WREG   = 8'h21,
                    OP_HALT   = 8'h30,
                    OP_RESUME = 8'h31,
                    OP_RESET  = 8'h32,
                    OP_SETPC  = 8'h33,
                    OP_STEP   = 8'h34,
                    OP_RUNTO  = 8'h35,
                    OP_ABORT  = 8'h36,
                    OP_BW     = 8'h40,
                    OP_BR     = 8'h41,
                    OP_REGDMP = 8'h42,
                    OP_BPSET  = 8'h50,
                    OP_BPCLR  = 8'h51,
                    OP_BPCTL  = 8'h52,
                    OP_BPADDR = 8'h53;
   // 调试控制台（P3.5）：取走 pending 的那个字符（读清，非幂等）。
   localparam [7:0] OP_CON    = 8'h04;

   localparam [7:0] ST_OK       = 8'h00,
                    ST_SUM_ERR  = 8'h01,
                    ST_BAD_OP   = 8'h02,
                    ST_TMO      = 8'h03,
                    ST_BAD_ADDR = 8'h04,
                    ST_NOT_HALT = 8'h05,
                    ST_OWN      = 8'h06,
                    ST_RDONLY   = 8'h07,
                    ST_RUN_TMO  = 8'h08,
                    ST_ABORT    = 8'h09,
                    ST_EVT      = 8'h80;   // 异步事件帧的 status

   localparam [31:0] PING_MAGIC = 32'h0011_4514;
   // 能力位：bit0-8 是 P3 落地的；bit12 是 P3.5 的调试控制台。
   //   bit9(RESET_ALL)、bit10/11(微码写/微码断点，P4) 都没做，仍然是 0。
   //   多报一位就会让主机脚本以为能用、然后在别的地方以奇怪的方式失败。
   localparam [15:0] CAPS       = 16'h11FF;   // +bit12 = 调试控制台（P3.5）
   localparam [7:0]  VER_MAJOR  = 8'd0;
   localparam [7:0]  VER_MINOR  = 8'd4;       // P3.5：调试控制台（CSR 15）

   // 停机原因（status_word[15:8]）
   localparam [7:0] R_NONE      = 8'd0,
                    R_HOST_HALT = 8'd1,
                    R_BP_PC     = 8'd2,
                    R_WP_WRITE  = 8'd3,
                    R_WP_READ   = 8'd4,
                    R_STEP_DONE = 8'd5,
                    R_RESET_DONE= 8'd6,
                    R_RUN_TMO   = 8'd7,
                    R_ABORT     = 8'd8;

   // 运行模式
   localparam [2:0] RM_STOP  = 3'd0,
                    RM_RUN   = 3'd1,
                    RM_CYCLE = 3'd2,
                    RM_MICRO = 3'd3,
                    RM_INST  = 3'd4,
                    RM_BND   = 3'd5;   // 跑到下一个 mpc==4（同步停机）

   // 步进粒度（与 RM_* 的编码刻意错开一位，见 P_EXEC）
   localparam [1:0] G_CYCLE = 2'd0, G_MICRO = 2'd1, G_INST = 2'd2;

   // 断点类型
   localparam [1:0] BP_PC = 2'd0, BP_WR = 2'd1, BP_RD = 2'd2;

   //========================================================================
   // 帧首重同步用的"已知 op"表。与下面 P_EXEC 的 case 分支一一对应。
   //========================================================================
   function known_op;
      input [7:0] op;
      begin
         known_op = (op == OP_PING) || (op == OP_ID)   || (op == OP_STAT) ||
                    (op == OP_DMCFG)|| (op == OP_LB)   || (op == OP_RREG) ||
                    (op == OP_CON)  || (op == OP_SB)   || (op == OP_WREG) ||
                    (op == OP_HALT) ||
                    (op == OP_RESUME)|| (op == OP_RESET)|| (op == OP_SETPC) ||
                    (op == OP_STEP) || (op == OP_RUNTO)|| (op == OP_ABORT)|| (op == OP_BW) ||
                    (op == OP_BR)   || (op == OP_REGDMP)|| (op == OP_BPSET) ||
                    (op == OP_BPCLR)|| (op == OP_BPCTL)|| (op == OP_BPADDR);
      end
   endfunction

   function [7:0] byte_sel;
      input [31:0] w;
      input [1:0]  s;
      begin
         case (s)
           2'd0:    byte_sel = w[7:0];
           2'd1:    byte_sel = w[15:8];
           2'd2:    byte_sel = w[23:16];
           default: byte_sel = w[31:24];
         endcase
      end
   endfunction

   //========================================================================
   // 链路
   //========================================================================
   reg        tx_start;
   reg  [7:0] tx_data;
   wire       tx_busy, tx_done;

   uart_tx_std_impl utx
     (
      .clk(clk), .rst(rst),
      .reload(RELOAD),
      .start(tx_start), .data(tx_data),
      .tx(uart_tx), .busy(tx_busy), .done(tx_done)
      );

   wire [7:0] rx_data;
   wire       rx_valid;

   uart_rx_std_impl urx
     (
      .clk(clk), .rst(rst), .rx(uart_rx),
      .reload(RELOAD),
      .data(rx_data), .valid(rx_valid)
      );

   //========================================================================
   // 帧组装
   //========================================================================
   reg  [7:0] sh [0:9];
   reg  [3:0] fcnt;
   reg  [7:0] sum_acc;
   reg        frame_ready;

   reg  [7:0] cmd_op;
   reg  [31:0] cmd_addr, cmd_data;

   reg  [7:0] resp_status;
   reg  [31:0] resp_data;

   reg  [7:0] txbuf [0:5];
   reg  [3:0] tcnt;

   wire [7:0] rsum = resp_status + resp_data[7:0] + resp_data[15:8]
                   + resp_data[23:16] + resp_data[31:24];

   //========================================================================
   // 总线事务 FSM
   //========================================================================
   localparam BS_IDLE = 2'd0, BS_WAIT = 2'd1, BS_DROP = 2'd2;

   reg  [1:0] bstate;
   reg        b_start;
   reg        b_done;
   reg  [31:0] b_rdata;
   reg        b_we;
   reg  [31:0] b_addr, b_wdata;
   reg  [3:0]  b_byte_en;
   reg        b_nodev;
   reg        b_viol;

   assign req_valid   = (bstate == BS_WAIT);
   assign req_we      = b_we;
   assign req_addr    = b_addr;
   assign req_wdata   = b_wdata;
   assign req_byte_en = b_byte_en;

   always@(posedge clk)
     if (rst) begin
        bstate  <= BS_IDLE;
        b_done  <= 1'b0;
        b_rdata <= 32'h0;
        b_nodev <= 1'b0;
        b_viol  <= 1'b0;
     end else begin
        b_done <= 1'b0;
        case (bstate)
          BS_IDLE : if (b_start && req_ready) bstate <= BS_WAIT;
          BS_WAIT : if (req_done) begin
                       b_rdata <= req_rdata;
                       b_nodev <= req_nodev;
                       b_viol  <= req_viol;
                       b_done  <= 1'b1;
                       bstate  <= BS_DROP;
                    end
          BS_DROP : bstate <= BS_IDLE;
          default : bstate <= BS_IDLE;
        endcase
     end

   //========================================================================
   // 执行控制状态
   //========================================================================
   reg  [2:0]  rm;             // 运行模式
   reg  [31:0] rm_cnt;         // 剩余拍数/步数
   reg  [7:0]  rm_reason;      // 计数完成时报的原因
   reg  [7:0]  rm_code;        // 计数完成时报的 code
   reg         inst_armed;     // RM_INST：已经离开过 mpc==4
   reg  [11:0] mpc_prev;       // RM_MICRO：上一次的 mpc
   reg  [31:0] rm_tmo;         // 运行看门狗计数
   reg  [31:0] rm_tmo_max;     // 0 = 关

   reg  [7:0]  stop_reason, stop_code;
   reg  [3:0]  bp_hit_mask;
   // 断点命中槽位的**快照**（2026-10-09）：见 FSM 里"断点停机拆成两拍"那一段。
   //   停机那一拍只把命中槽位锁下来，下一拍才用它算 reason/code/mask。
   //   动机：mc_mpc 是 negedge 寄存器，凡是从它出发到 posedge 触发器的路径
   //   只有**半个周期**预算，而 bp_sel -> bp_type[] -> bp_reason 那段（约 3 级）
   //   本来就在这条跨沿路径上。
   reg  [1:0]  bp_sel_r;
   reg  [3:0]  bp_mask_r;
   reg         bp_snap;
   reg         evt_pending;
   reg  [31:0] hit_pc, hit_addr, hit_data;

   // 断点 4 槽
   reg  [31:0] bp_addr [0:3];
   reg  [1:0]  bp_type [0:3];
   reg         bp_en   [0:3];
   reg         bp_temp [0:3];
   reg         wp_armed;       // watchpoint 一次性武装（命中后要等它不再匹配才重新武装）

   //========================================================================
   // 调试控制台（P3.5，doc §3.8）
   //   一个字节的暂存 + pending 位，**没有 FIFO**。字符来源是 CPU 指令侧
   //   CSR 写（号 == 15）；去向是 0x04 CON 命令的响应。
   //
   //   为什么需要 con_idle / con_ready：没有 FIFO 就一定得有一方等另一方。
   //   这里让**软件**等：`csrr` 读 CSR 15 的 bit0，为 1 才 `csrrw` 写下一个字符。
   //   但如果没人读（上电自跑、主机没 attach、或 attach 了但没在 `con` 里看），
   //   让程序一直等就等于把目标挂死/拖慢。所以：
   //     con_ready = !con_pend || !con_watching
   //   `con_watching` = 最近 CON_IDLE_MAX 拍内收到过 0x04 CON（主机在看着）。
   //   没人看时 ready 恒 1，字符直接丢（计数），程序全速跑。
   //========================================================================
   localparam [11:0] CON_CSR     = 12'h00F;   // 与 cpu_2bus_ver.v 的 CSR_CON 同号
   // ~150ms @27MHz。主机轮询间隔是几 ms，远小于它；人离开终端后 ~150ms 自动放开。
   localparam [21:0] CON_IDLE_MAX = 22'd4_000_000;

   reg         con_pend;
   reg  [7:0]  con_byte;
   reg  [15:0] con_drop;       // 被覆盖/丢弃的字符数（饱和）
   reg  [21:0] con_idle;       // 距离上一次 CON 的拍数（饱和）
   reg         con_ready_r;    // 打一拍再给 CPU（避免把组合逻辑塞进 CSR 读通路）
   reg         csr_iwe_r;      // csr_iwe 的上一拍：只认上升沿

   wire        con_watching = (con_idle != CON_IDLE_MAX);
   wire        con_push     = csr_iwe && (csr_iidx == CON_CSR) && !csr_iwe_r;

   assign con_ready = con_ready_r;

   always@(posedge clk)
     if (rst) con_ready_r <= 1'b1;
     else     con_ready_r <= !con_pend || !con_watching;

   // ⚠ con_idle 的"加一"在主状态机那个 always 块里（和 OP_CON 的清零同一个块）——
   //   两个 always 块驱动同一个 reg 是非法的。

   // 流式读的上下文
   reg  [7:0]  s_status;       // 尾部要回的状态
   reg  [7:0]  s_sum;
   reg  [7:0]  s_cur;          // 当前载荷字节（累加和用）
   reg  [31:0] s_left;         // 剩余字节数
   reg  [31:0] s_addr;         // BURST_R：当前字节地址
   reg  [7:0]  s_widx;         // REGDMP：当前字索引
   reg  [1:0]  s_boff;         // REGDMP：字内字节偏移
   reg         s_isreg;        // 1 = 来源是 CPU 状态口，0 = 内存
   reg         s_stream;       // P_TXN 之后进流式阶段

   //========================================================================
   // 停机 / 使能
   //========================================================================
   assign debug_stop = (rm == RM_STOP);
   // CPU 走一拍的条件：不在停机态，或者正在"只写一个寄存器/改一次 PC"。
   //   ⚠ 后两项在停机期间**单独**放一拍：cpu 的 mcode_ctrl 仍拿 ce=0，所以 mpc 不动。
   //   ⚠ `| rst` 不能省：复位必须以**时钟沿**生效。若上电状态是停着
   //     （见下面 DBG_BOOT_HALT），`rm != RM_STOP` 就是 0，光靠它复位期间
   //     一拍都不走，板上就表现为上电完全没反应。
   assign cpu_ce     = (rm != RM_STOP) | dbg_rf_we | dbg_pc_we | cpu_rst | rst;

   //========================================================================
   // 断点比较（组合）
   //   ⚠ PC 断点必须用**组合的 `dbg_mpc == 1`**，不能用 get_instr_opcode：
   //     后者是寄存器，在 DM 采样它的**同一拍**才置 1，DM 只能看到旧值 0 ——
   //     用它就会晚半拍，那时 PC 已经 +4、mpc 已经跳到 entry，
   //     停机状态变成"PC 指向下一条却停在指令中间"，显示出来的 PC 全是错的。
   //   ⚠ 2026-11 取指预取把取指公操作压到 2 个字（mpc 0..1），停机点跟着挪到 1。
   //     字序见 mcode_srcs/00-0-ifetch-public-operate-nop。
   //========================================================================
   wire       pc_bnd = (dbg_mpc == 12'd1);

   // watchpoint 只看**程序发起**的访存：取指预取是后台的顺序读，不是程序行为
   //   （2026-11 取指预取；cpu_req_is_pref 由 CPU 的仲裁器给出）。
   wire       cpu_req_is_mem = cpu_req_valid && !cpu_req_is_pref;

   wire [3:0] bp_match;      // 各槽当前是否匹配（watchpoint 还要看 wp_armed）
   wire [3:0] wp_match;      // 只看 watchpoint 的原始匹配（用于重新武装）
   wire       bp_any;
   wire [1:0] bp_sel;

   assign bp_match[0] = bp_en[0] && ((bp_type[0] == BP_PC)
                       ? (pc_bnd && (dbg_past_pc == bp_addr[0]))
                       : (wp_armed && cpu_req_is_mem &&
                          (bp_type[0] == BP_WR ? cpu_req_we : !cpu_req_we) &&
                          (cpu_req_addr == bp_addr[0])));
   assign bp_match[1] = bp_en[1] && ((bp_type[1] == BP_PC)
                       ? (pc_bnd && (dbg_past_pc == bp_addr[1]))
                       : (wp_armed && cpu_req_is_mem &&
                          (bp_type[1] == BP_WR ? cpu_req_we : !cpu_req_we) &&
                          (cpu_req_addr == bp_addr[1])));
   assign bp_match[2] = bp_en[2] && ((bp_type[2] == BP_PC)
                       ? (pc_bnd && (dbg_past_pc == bp_addr[2]))
                       : (wp_armed && cpu_req_is_mem &&
                          (bp_type[2] == BP_WR ? cpu_req_we : !cpu_req_we) &&
                          (cpu_req_addr == bp_addr[2])));
   assign bp_match[3] = bp_en[3] && ((bp_type[3] == BP_PC)
                       ? (pc_bnd && (dbg_past_pc == bp_addr[3]))
                       : (wp_armed && cpu_req_is_mem &&
                          (bp_type[3] == BP_WR ? cpu_req_we : !cpu_req_we) &&
                          (cpu_req_addr == bp_addr[3])));

   assign wp_match[0] = bp_en[0] && (bp_type[0] != BP_PC) && cpu_req_is_mem &&
                        (bp_type[0] == BP_WR ? cpu_req_we : !cpu_req_we) &&
                        (cpu_req_addr == bp_addr[0]);
   assign wp_match[1] = bp_en[1] && (bp_type[1] != BP_PC) && cpu_req_is_mem &&
                        (bp_type[1] == BP_WR ? cpu_req_we : !cpu_req_we) &&
                        (cpu_req_addr == bp_addr[1]);
   assign wp_match[2] = bp_en[2] && (bp_type[2] != BP_PC) && cpu_req_is_mem &&
                        (bp_type[2] == BP_WR ? cpu_req_we : !cpu_req_we) &&
                        (cpu_req_addr == bp_addr[2]);
   assign wp_match[3] = bp_en[3] && (bp_type[3] != BP_PC) && cpu_req_is_mem &&
                        (bp_type[3] == BP_WR ? cpu_req_we : !cpu_req_we) &&
                        (cpu_req_addr == bp_addr[3]);
   wire wp_any = |wp_match;

   assign bp_any = |bp_match;
   assign bp_sel = bp_match[0] ? 2'd0 : bp_match[1] ? 2'd1 :
                   bp_match[2] ? 2'd2 : 2'd3;

   // 槽类型 -> 停机原因。它只吃**配置寄存器** bp_type，与 mpc 无关，
   // 所以四个槽先各算一份，bp_reason 就只剩"按 bp_sel_r 选一个"这一级。
   // 原来写的是 bp_type[bp_sel]（变量下标 = 一次 4:1 读）再比较，
   // 那 2 级正好压在 mc_mpc 那条**只有半周期**的跨沿路径上。
   function [7:0] rsn_of;
      input [1:0] t;
      begin
         rsn_of = (t == BP_PC) ? R_BP_PC :
                  (t == BP_WR) ? R_WP_WRITE : R_WP_READ;
      end
   endfunction

   wire [7:0] bp_reason = (bp_sel_r == 2'd0) ? rsn_of(bp_type[0]) :
                          (bp_sel_r == 2'd1) ? rsn_of(bp_type[1]) :
                          (bp_sel_r == 2'd2) ? rsn_of(bp_type[2]) :
                                               rsn_of(bp_type[3]);

   //========================================================================
   // 状态字（STAT / 异步事件的 data）
   //========================================================================
   wire [31:0] status_word = {stop_code, stop_reason,
                              debug_stop, cpu_rst,
                              pc_bnd,
                              (rm_tmo_max != 32'h0),
                              bp_hit_mask};

   //========================================================================
   // 协议状态机
   //========================================================================
   localparam [3:0] P_WAIT = 4'd0,
                    P_CHECK= 4'd1,
                    P_EXEC = 4'd2,
                    P_LBW  = 4'd3,
                    P_SB_S = 4'd4,   // SB 事务
                    P_RXL  = 4'd5,
                    P_RXW  = 4'd6,
                    P_RSTW = 4'd7,
                    P_TXL  = 4'd8,
                    P_TXD  = 4'd9,
                    P_TXW  = 4'd10,
                    P_TXN  = 4'd11,
                    P_DONE = 4'd12,
                    P_RREG = 4'd13,  // RREG: 等 dbg_idx 生效
                    P_WRW  = 4'd14,  // WREG: 写脉冲那一拍
                    P_SETP = 4'd15;  // SETPC: 写 PC + 复位微码

   // 额外的状态（4 位放不下了，用 5 位）
   localparam [4:0] P_WSTOP = 5'd16, // 阻塞式等待停机（STEP / 同步 HALT）
                    P_STRM  = 5'd17, // 流式载荷：准备下一个字节
                    P_STRMR = 5'd18, // REGDMP：等 dbg_state 稳定
                    P_STRMD = 5'd19, // BURST_R：等读事务
                    P_STRMT = 5'd20, // 等这一拍字节发完
                    P_STRT0 = 5'd21, // 尾字节 {status}
                    P_STRT1 = 5'd22, // 尾字节 {sum}
                    P_STRT2 = 5'd23,
                    P_WRR   = 5'd24, // WREG: 等 regf 的写入落地后再回读
                    // regf 换成 BSRAM 之后读口变成**同步**（数据比地址晚一拍），
                    // 下面三个状态就是为此各补的那一拍。见 rtl-design/regf.v 顶部的说明。
                    P_RREGR = 5'd25, // RREG：等 dbg_state 从同步读口出来
                    P_STRMR2= 5'd26, // REGDMP：同上，每个状态字都多等一拍
                    P_WRR2  = 5'd27; // WREG：写入已落地，再从同步读口取回读值

   reg  [4:0]  pst;

   // DM 正在从 regf 取 dbg_state：把 regf 端口 A 的地址让给 dbg_idx。
   //   regf 换成双口 BSRAM 之后只剩两个物理读口，调试读口复用了 rd1 那一个
   //   （见 rtl-design/regf.v 顶部）。
   //   ⚠ 两个限定条件都是必须的，少一个就会**静默改坏正在跑的程序**：
   //     * `dbg_idx[7:4] == 0` —— 只有 0x00-0x0F 是寄存器。0x10-0x1F 是
   //       PC/mpc/指令字…（cpu_2bus_ver.v 的 dbg_val case），根本不碰 regf，
   //       所以 doc §3.4 那个"跑着采样 PC"的用途不受影响。
   //     * `rm == RM_STOP` —— 运行中抢端口 A 会让 rd1 变成 regs[dbg_idx]，
   //       CPU 若正好在这一拍锁存 ALU 操作数就拿到错值。
   //   于是"运行中读通用寄存器"这条路被关掉了，OP_RREG / OP_REGDMP 会在
   //   译码处直接回 ST_NOT_HALT —— 见下面两处。旧代码靠第三个专用读口
   //   才支持它，双口 BSRAM 没有第三个口。
   assign dbg_rf_re  = (dbg_idx[7:4] == 4'h0) && (rm == RM_STOP) &&
                       ((pst == P_RREG)  | (pst == P_RREGR) |
                        (pst == P_WRW)   | (pst == P_WRR)   | (pst == P_WRR2) |
                        (pst == P_STRMR) | (pst == P_STRMR2));

   // DM 正在取 CSR：窗口 + 状态两重限定，理由见端口声明处。
   //   状态集和 dbg_rf_re 完全一样 —— P_WRW/P_WRR/P_WRR2 是**写后回读**那一串。
   assign dbg_csr_re = (dbg_idx[7:4] == 4'h2) &&
                       ((pst == P_RREG)  | (pst == P_RREGR) |
                        (pst == P_WRW)   | (pst == P_WRR)   | (pst == P_WRR2) |
                        (pst == P_STRMR) | (pst == P_STRMR2));

   reg  [7:0]  rst_cnt;
   reg  [31:0] bcnt, burst_len;
   reg  [31:0] bgood;
   reg  [15:0] bsum;
   reg         b_bad;
   reg  [7:0]  b_badst;

   wire [32:0] bcnt_next = {1'b0, bcnt} + 33'd1;

   // 只在"等帧"时收整帧（发响应/做总线事务期间到达的字节丢掉 —— 停等流控）。
   //   ⚠ **刻意不看 rm**：运行期间也要能收命令，否则"停下来"这件事本身就没法
   //   用命令表达（曾想过"运行期间任何字节都当中断"，但那样主机的 HALT 帧
   //   第 2 个字节就会被当成帧首，直接失步）。Ctrl-C 改走明确的 OP_ABORT。
   wire frame_rx_en = (pst == P_WAIT);

   // ---- 字节间超时（单位是位周期数，见文件头）----
   wire [23:0] bit_ticks = {8'h0, RELOAD} + 24'd1;
   wire [23:0] tmo_max   = (pst == P_RXL) ? (TMO_BURST_BITS * bit_ticks)
                                          : (TMO_FRAME_BITS * bit_ticks);
   wire        tmo_armed = (pst == P_RXL) ||
                           ((pst == P_WAIT) && (fcnt != 4'h0));
   reg  [23:0] tmo_cnt;
   wire        tmo_hit   = tmo_armed && (tmo_cnt == tmo_max);

   // ---- 异步事件帧的"链路空闲"闸门 ----
   //   为什么需要它：发响应期间到达的字节是要丢的（停等流控）。如果事件帧
   //   和主机刚发出的命令帧撞在一起，命令帧的前几个字节会被丢掉 → 主机超时重传。
   //   命令都是幂等的，重传能自愈；但对"运行到断点"这类不幂等的命令就难受了。
   //   所以加一道闸：**只在 DM 连续空闲 ≥ 约 1.6 个字节时间**时才发事件帧。
   //   主机在提示符下等断点时链路本来就是长时间空闲的，于是事件照样即时；
   //   而主机正在发命令时一定不空闲，事件自动让路。
   //   （主机同时也轮询 STAT，信息不会丢 —— 见 doc §2.3。）
   wire [23:0] evt_idle_max = TMO_FRAME_BITS * bit_ticks;
   reg  [23:0] idle_cnt;

   always@(posedge clk)
     if (rst) tmo_cnt <= 24'h0;
     else if (!tmo_armed || rx_valid) tmo_cnt <= 24'h0;
     else if (tmo_cnt != tmo_max)     tmo_cnt <= tmo_cnt + 24'h1;

   always@(posedge clk)
     if (rst) idle_cnt <= 24'h0;
     else if ((pst != P_WAIT) || (fcnt != 4'h0)) idle_cnt <= 24'h0;
     else if (idle_cnt != evt_idle_max)          idle_cnt <= idle_cnt + 24'h1;

   integer j, k;

   always@(posedge clk)
     if (rst) begin
        pst         <= P_WAIT;
        b_start     <= 1'b0;
        b_we        <= 1'b0;
        b_addr      <= 32'h0;
        b_wdata     <= 32'h0;
        b_byte_en   <= 4'h0;
        tx_start    <= 1'b0;
        tx_data     <= 8'h0;
        fcnt        <= 4'h0;
        sum_acc     <= 8'h0;
        frame_ready <= 1'b0;
        cmd_op      <= 8'h0;
        cmd_addr    <= 32'h0;
        cmd_data    <= 32'h0;
        resp_status <= 8'h0;
        resp_data   <= 32'h0;
        tcnt        <= 4'h0;
        rst_cnt     <= 8'h0;
        bcnt        <= 32'h0;
        burst_len   <= 32'h0;
        bgood       <= 32'h0;
        b_bad       <= 1'b0;
        b_badst     <= ST_OK;
        bsum        <= 16'h0;
        cpu_rst     <= 1'b0;
        dbg_idx     <= 8'h0;
        dbg_rf_we   <= 1'b0;
        dbg_rf_wa   <= 4'h0;
        dbg_rf_wd   <= 32'h0;
        dbg_pc_we   <= 1'b0;
        dbg_pc_val  <= 32'h0;
        dbg_mcrst   <= 1'b0;
        // 上电状态：默认**跑起来**。这是"上电就跑缺省镜像"那条行为的来源，
        //   也是 dbg-tb 里"还没 HALT 时总线命令回 NOT_HALT"的判据。
        //   要"上电停着、等调试器发话"就综合时加 `-D DBG_BOOT_HALT`
        //   （tops/dbg/Makefile 里写了用法）。上电状态是**综合期**行为，
        //   运行期没有别的办法能改。
`ifdef DBG_BOOT_HALT
        rm          <= RM_STOP;
        stop_reason <= R_HOST_HALT;
`else
        rm          <= RM_RUN;
        stop_reason <= R_NONE;
`endif
        rm_cnt      <= 32'h0;
        rm_reason   <= R_NONE;
        rm_code     <= 8'h0;
        inst_armed  <= 1'b0;
        mpc_prev    <= 12'h0;
        rm_tmo      <= 32'h0;
        rm_tmo_max  <= 32'h0;
        stop_code   <= 8'h0;
        bp_hit_mask <= 4'h0;
        bp_sel_r    <= 2'h0;
        bp_mask_r   <= 4'h0;
        bp_snap     <= 1'b0;
        evt_pending <= 1'b0;
        hit_pc      <= 32'h0;
        hit_addr    <= 32'h0;
        hit_data    <= 32'h0;
        wp_armed    <= 1'b1;
        con_pend    <= 1'b0;
        con_byte    <= 8'h0;
        con_drop    <= 16'h0;
        con_idle    <= CON_IDLE_MAX;
        csr_iwe_r   <= 1'b0;
        s_status    <= ST_OK;
        s_sum       <= 8'h0;
        s_cur       <= 8'h0;
        s_left      <= 32'h0;
        s_addr      <= 32'h0;
        s_widx      <= 8'h0;
        s_boff      <= 2'h0;
        s_isreg     <= 1'b0;
        s_stream    <= 1'b0;
        for (j = 0; j < 10; j = j + 1) sh[j]    <= 8'h0;
        for (j = 0; j < 6;  j = j + 1) txbuf[j] <= 8'h0;
        for (k = 0; k < 4;  k = k + 1) begin
           bp_addr[k] <= 32'h0;
           bp_type[k] <= BP_PC;
           bp_en[k]   <= 1'b0;
           bp_temp[k] <= 1'b0;
        end
     end
     else begin
        // tx_start / 写脉冲都必须是**严格的单拍脉冲**
        tx_start  <= 1'b0;
        frame_ready <= 1'b0;
        dbg_rf_we  <= 1'b0;
        dbg_csr_we <= 1'b0;
        dbg_pc_we  <= 1'b0;
        dbg_mcrst  <= 1'b0;

        // 控制台「主机在看着」的空闲计数（饱和）。收到 0x04 CON 时在下面清零。
        if (con_idle != CON_IDLE_MAX) con_idle <= con_idle + 22'd1;

        //---------------- 帧组装 ----------------
        if (frame_rx_en && rx_valid) begin
           if (!(fcnt == 4'h0 && !known_op(rx_data))) begin
              sh[fcnt] <= rx_data;
              if (fcnt == 4'h0)     sum_acc <= rx_data;
              else if (fcnt < 4'h9) sum_acc <= sum_acc + rx_data;
              fcnt    <= fcnt + 4'h1;
              if (fcnt == 4'h9) frame_ready <= 1'b1;
           end
        end

        if (pst == P_DONE) begin
           fcnt    <= 4'h0;
           sum_acc <= 8'h0;
        end

        //---------------- watchpoint 的一次性武装 ----------------
        //   命中后清零；等它不再匹配了再置回。否则恢复执行时 req_valid
        //   还举在同一个地址上，会立刻重复命中。
        if (!wp_any) wp_armed <= 1'b1;

        //---------------- 执行控制（与协议状态机同块，避免多驱动）----------------
        if (rm != RM_STOP) begin
           // 看门狗：以 clk 拍计数（饱和）
           if (rm_tmo != 32'hFFFF_FFFF) rm_tmo <= rm_tmo + 32'd1;

           if ((rm_tmo_max != 32'h0) && (rm_tmo >= rm_tmo_max)) begin
              // ① 看门狗超时
              rm          <= RM_STOP;
              stop_reason <= R_RUN_TMO;
              stop_code   <= 8'h0;
              evt_pending <= 1'b1;
              hit_pc      <= dbg_past_pc;
           end
           else if (bp_any) begin
              // ② 断点 / watchpoint 命中
              //
              // ⚠ 这里**拆成两拍**（2026-10-09）。这一拍只做两件事：
              //     1) **控制动作**（rm/evt/hit_*/wp_armed）—— 它只依赖 bp_any，
              //        离 mc_mpc 只有 ~5 级；
              //     2) 把"命中的是哪个槽"**锁**下来。
              //   而 stop_reason / stop_code / bp_hit_mask 要走
              //   bp_sel -> bp_type[] -> bp_reason 那一套，全部留到下一拍
              //   （见下面 `if (bp_snap)`）。
              //
              //   为什么要拆：mc_mpc 是 **negedge** 寄存器，从它出发到 posedge
              //   触发器的路径只有**半个周期**预算。拆之前这条链是 12 级
              //   （bp 锥 8 级 + 状态机 case/if 折进 D 的 4 级），
              //   在 60MHz 下等于要 8.33ns；拆之后跨沿只剩到 bp_any / bp_sel_r，
              //   剩下的 reason/code/mask 全变成 posedge->posedge 的整周期路径。
              //
              //   为什么晚一拍拿到的是**同一组值**：下一拍 rm 已经是 RM_STOP，
              //   CPU 的 ce 被拉低、mpc 冻住，所以 bp_sel/bp_match 也就冻住了；
              //   何况这两个值是被显式锁进 bp_sel_r/bp_mask_r 的，与冻不冻无关。
              rm            <= RM_STOP;
              bp_sel_r      <= bp_sel;
              bp_mask_r     <= bp_match;
              bp_snap       <= 1'b1;
              evt_pending   <= 1'b1;
              hit_pc        <= dbg_past_pc;
              hit_addr      <= cpu_req_addr;
              hit_data      <= cpu_req_wdata;
              wp_armed      <= 1'b0;
              for (k = 0; k < 4; k = k + 1)
                if (bp_temp[k] && bp_match[k]) bp_en[k] <= 1'b0;  // 临时断点自动清除
           end
           else begin
              // ③ 步进 / 同步停机的计数
              case (rm)
                RM_BND: if (pc_bnd) begin
                           rm          <= RM_STOP;
                           stop_reason <= rm_reason;
                           stop_code   <= rm_code;
                           evt_pending <= 1'b1;
                           hit_pc      <= dbg_past_pc;
                        end
                RM_CYCLE: if (rm_cnt <= 32'd1) begin
                             rm          <= RM_STOP;
                             stop_reason <= rm_reason;
                             stop_code   <= rm_code;
                             evt_pending <= 1'b1;
                             hit_pc      <= dbg_past_pc;
                          end else
                             rm_cnt <= rm_cnt - 32'd1;
                RM_MICRO: if (dbg_mpc != mpc_prev) begin
                             mpc_prev <= dbg_mpc;
                             if (rm_cnt <= 32'd1) begin
                                rm          <= RM_STOP;
                                stop_reason <= rm_reason;
                                stop_code   <= rm_code;
                                evt_pending <= 1'b1;
                                hit_pc      <= dbg_past_pc;
                             end else
                                rm_cnt <= rm_cnt - 32'd1;
                          end
                RM_INST:  begin
                             if (!pc_bnd) inst_armed <= 1'b1;
                             else if (inst_armed) begin
                                inst_armed <= 1'b0;
                                if (rm_cnt <= 32'd1) begin
                                   rm          <= RM_STOP;
                                   stop_reason <= rm_reason;
                                   stop_code   <= rm_code;
                                   evt_pending <= 1'b1;
                                   hit_pc      <= dbg_past_pc;
                                end else
                                   rm_cnt <= rm_cnt - 32'd1;
                             end
                          end
                default: ;   // RM_RUN：只有断点/看门狗/打断能停下来
              endcase
           end
        end

        //---------------- 断点停机后的下一拍：抄观察字段 ----------------
        //   放在执行控制块**之后**，所以它覆盖上面任何一支对这几个字段的赋值。
        //   代价只有 1 拍，而且**看不见**：这几个字段是纯观察量（进 status_word，
        //   异步事件帧还要等 idle_cnt >= evt_idle_max 才组装，那是几十~几百拍）。
        //   收益：mc_mpc -> ... -> bp_reason -> 状态机 case/if mux 那一整段
        //   从"跨沿的半周期路径"变成"锁存后按整周期走"。
        if (bp_snap) begin
           stop_reason <= bp_reason;
           stop_code   <= {6'h0, bp_sel_r};
           bp_hit_mask <= bp_mask_r;
           bp_snap     <= 1'b0;
        end

        //---------------- 命令状态机 ----------------
        case (pst)

          P_WAIT: begin
             if (evt_pending && (idle_cnt >= evt_idle_max)) begin
                // 异步事件帧：status = 0x80，data = 状态字
                evt_pending <= 1'b0;
                resp_status <= ST_EVT;
                resp_data   <= status_word;
                pst         <= P_TXL;
             end
             else if (frame_ready) pst <= P_CHECK;
             else if (tmo_hit) begin
                fcnt    <= 4'h0;
                sum_acc <= 8'h0;
             end
          end

          P_CHECK: begin
             if (sum_acc == sh[9]) begin
                cmd_op   <= sh[0];
                cmd_addr <= {sh[4], sh[3], sh[2], sh[1]};
                cmd_data <= {sh[8], sh[7], sh[6], sh[5]};
                pst      <= P_EXEC;
             end else begin
                resp_status <= ST_SUM_ERR;
                resp_data   <= 32'h0;
                pst         <= P_TXL;
             end
          end

          P_EXEC: begin
             case (cmd_op)

               OP_PING: begin
                  resp_status <= ST_OK;
                  resp_data   <= PING_MAGIC;
                  pst         <= P_TXL;
               end

               OP_ID: begin
                  resp_status <= ST_OK;
                  resp_data   <= {CAPS, VER_MAJOR, VER_MINOR};
                  pst         <= P_TXL;
               end

               OP_STAT: begin
                  resp_status <= ST_OK;
                  resp_data   <= status_word;
                  pst         <= P_TXL;
               end

               OP_CON: begin
                  // 调试控制台：把 pending 的那个字符取走（**读清**，非幂等）。
                  //   data = {丢弃计数[15:0], 7'h0, pending, 字符[7:0]}
                  //   同时清 con_idle：主机在看着（见文件头的控制台说明）。
                  //   ⚠ 不碰总线，所以 CPU 跑着也能答 —— 这是它能给打印做反压的
                  //     前提（程序正卡在 dbg_putc 的等待循环里也能被服务）。
                  resp_status <= ST_OK;
                  resp_data   <= {con_drop, 7'h0, con_pend, con_byte};
                  con_pend    <= 1'b0;
                  con_idle    <= 22'd0;
                  pst         <= P_TXL;
               end

               OP_DMCFG: begin
                  // addr = 运行看门狗上限（0 = 关）
                  rm_tmo_max  <= cmd_addr;
                  resp_status <= ST_OK;
                  resp_data   <= cmd_addr;
                  pst         <= P_TXL;
               end

               OP_RREG: begin
                  if (cmd_addr >= 32'h30) begin
                     // 窗口只有 0x00-0x1F（GPR + 状态）和 0x20-0x2F（CSR），
                     //   越界**精确拒绝**（不别名到别的状态）
                     resp_status <= ST_BAD_ADDR;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else if (cmd_addr < 32'h10 && !debug_stop) begin
                     // 0x00-0x0F 是通用寄存器，只能从 regf 端口 A 取；运行中抢
                     //   端口 A 会改坏 CPU 的操作数（见 dbg_rf_re 处）。所以读
                     //   寄存器必须停机 —— 与 OP_WREG 同一条规矩。
                     //   0x10-0x1F 是 PC/mpc/…，不碰 regf，跑着读不受影响。
                     resp_status <= ST_NOT_HALT;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else begin
                     dbg_idx <= cmd_addr[7:0];
                     pst     <= P_RREG;
                  end
               end

               OP_WREG: begin
                  if (!debug_stop) begin
                     resp_status <= ST_NOT_HALT;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else if (cmd_addr >= 32'h20 && cmd_addr < 32'h30) begin
                      // 0x20-0x2F 是 **CSR 窗口，可写** —— 和 0x10-0x1F 那一窗
                      //   （PC/mpc/... 只读、PC 要走 SETPC）不同：CSR 本来就是
                      //   软件能写的东西，调试器只是换了个发起者。
                      //   目标 CSR 由 cpu 按 dbg_idx[3:0] 译码；不存在的号写不动。
                      dbg_idx    <= cmd_addr[7:0];
                      dbg_csr_we <= 1'b1;
                      dbg_csr_wd <= cmd_data;
                      pst        <= P_WRW;
                  end else if (cmd_addr >= 32'h10) begin
                     // 0x10-0x1F 是 PC/mpc/... 那一窗，只读（PC 要用 SETPC）
                     resp_status <= ST_RDONLY;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else if (cmd_addr == 32'h0) begin
                     // r0 硬连线 0，写不进去
                     resp_status <= ST_RDONLY;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else begin
                     dbg_idx   <= cmd_addr[7:0];
                     dbg_rf_we <= 1'b1;
                     dbg_rf_wa <= cmd_addr[3:0];
                     dbg_rf_wd <= cmd_data;
                     pst       <= P_WRW;
                  end
               end

               OP_HALT: begin
                  if (cmd_addr[0] && !(debug_stop && pc_bnd)) begin
                     // 同步停机：跑到下一个指令边界再停，然后阻塞式回响应
                     rm          <= RM_BND;
                     rm_reason   <= R_HOST_HALT;
                     rm_code     <= 8'h0;
                     rm_tmo      <= 32'h0;
                     evt_pending <= 1'b0;
                     pst         <= P_WSTOP;
                  end else begin
                     rm          <= RM_STOP;
                     stop_reason <= R_HOST_HALT;
                     stop_code   <= 8'h0;
                     bp_hit_mask <= 4'h0;
                     resp_status <= ST_OK;
                     // 两条来路：addr0=0 的立即停机，或请求了同步停机但 CPU
                     //   **已经在边界上**（debug_stop && pc_bnd）→ 后者语义上
                     //   等价于"同步停机立刻完成"，照 P_WSTOP 的格式回报原因；
                     //   只有 addr0=0 才按旧契约回 0。
                     resp_data   <= cmd_addr[0] ? {24'h0, R_HOST_HALT} : 32'h0;
                     pst         <= P_TXL;
                  end
               end

               OP_RESUME: begin
                  // 此刻不在总线事务中（在 P_EXEC），所以放开不会把半笔事务留给 CPU
                  rm          <= RM_RUN;
                  stop_reason <= R_NONE;
                  stop_code   <= 8'h0;
                  bp_hit_mask <= 4'h0;
                  rm_tmo      <= 32'h0;
                  resp_status <= ST_OK;
                  resp_data   <= 32'h0;
                  pst         <= P_TXL;
               end

               OP_RESET: begin
                  // cpu_ce 里带了 `| cpu_rst`，所以复位期间一定走拍（rst 要有沿才生效）。
                  //   默认复位完**继续跑**（与加调试之前一致）；要"复位后停着"给 flags[1]。
                  cpu_rst     <= 1'b1;
                  rm          <= cmd_addr[1] ? RM_STOP : RM_RUN;
                  stop_reason <= cmd_addr[1] ? R_RESET_DONE : R_NONE;
                  stop_code   <= 8'h0;
                  bp_hit_mask <= 4'h0;
                  rm_tmo      <= 32'h0;
                  rst_cnt     <= RST_CYCLES;
                  con_pend    <= 1'b0;   // 复位后旧程序残留的字符已无意义
                  pst         <= P_RSTW;
               end

               OP_ABORT: begin
                  // Ctrl-C：把正在跑的目标停下来。它是**显式命令**而不是
                  // "运行期间任何字节都算打断" —— 后者会让主机的 HALT 帧失步。
                  rm          <= RM_STOP;
                  stop_reason <= R_ABORT;
                  stop_code   <= 8'h0;
                  bp_hit_mask <= 4'h0;
                  resp_status <= ST_OK;
                  resp_data   <= 32'h0;
                  pst         <= P_TXL;
               end

               OP_SETPC: begin
                  if (!debug_stop) begin
                     resp_status <= ST_NOT_HALT;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else begin
                     dbg_pc_we  <= 1'b1;
                     dbg_pc_val <= cmd_addr;
                     dbg_mcrst  <= 1'b1;   // 同时把 mpc/opcode 复位回取指公操作
                     pst        <= P_SETP;
                  end
               end

               OP_STEP: begin
                  if (!debug_stop) begin
                     resp_status <= ST_NOT_HALT;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else if (cmd_addr == 32'h0) begin
                     resp_status <= ST_BAD_ADDR;   // 步 0 次没有意义
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else begin
                     rm_cnt      <= cmd_addr;
                     rm_reason   <= R_STEP_DONE;
                     rm_code     <= {6'h0, cmd_data[1:0]};
                     rm_tmo      <= 32'h0;
                     mpc_prev    <= dbg_mpc;
                     inst_armed  <= 1'b0;
                     evt_pending <= 1'b0;
                     case (cmd_data[1:0])
                       G_CYCLE: rm <= RM_CYCLE;
                       G_MICRO: rm <= RM_MICRO;
                       default: rm <= RM_INST;
                     endcase
                     pst <= P_WSTOP;
                  end
               end

               OP_RUNTO: begin
                  // 临时断点 + 自由运行；命中由异步事件上报
                  case (cmd_data[1:0])
                    2'd0: begin bp_addr[0] <= cmd_addr; bp_type[0] <= BP_PC;
                                bp_en[0] <= 1'b1; bp_temp[0] <= 1'b1; end
                    2'd1: begin bp_addr[1] <= cmd_addr; bp_type[1] <= BP_PC;
                                bp_en[1] <= 1'b1; bp_temp[1] <= 1'b1; end
                    2'd2: begin bp_addr[2] <= cmd_addr; bp_type[2] <= BP_PC;
                                bp_en[2] <= 1'b1; bp_temp[2] <= 1'b1; end
                    default: begin bp_addr[3] <= cmd_addr; bp_type[3] <= BP_PC;
                                bp_en[3] <= 1'b1; bp_temp[3] <= 1'b1; end
                  endcase
                  rm          <= RM_RUN;
                  stop_reason <= R_NONE;
                  rm_tmo      <= 32'h0;
                  resp_status <= ST_OK;
                  resp_data   <= {30'h0, cmd_data[1:0]};
                  pst         <= P_TXL;
               end

               OP_BPSET: begin
                  // data = {保留[31:22], temp[21], 保留[20]=0, en[20? 见下], ...}
                  //   实际编码：data[17:16]=type, data[20]=en, data[21]=temp,
                  //   data[1:0]=slot（上面几位刻意留空，方便主机拼）
                  case (cmd_data[1:0])
                    2'd0: begin bp_addr[0] <= cmd_addr; bp_type[0] <= cmd_data[17:16];
                                bp_en[0] <= cmd_data[20]; bp_temp[0] <= cmd_data[21]; end
                    2'd1: begin bp_addr[1] <= cmd_addr; bp_type[1] <= cmd_data[17:16];
                                bp_en[1] <= cmd_data[20]; bp_temp[1] <= cmd_data[21]; end
                    2'd2: begin bp_addr[2] <= cmd_addr; bp_type[2] <= cmd_data[17:16];
                                bp_en[2] <= cmd_data[20]; bp_temp[2] <= cmd_data[21]; end
                    default: begin bp_addr[3] <= cmd_addr; bp_type[3] <= cmd_data[17:16];
                                bp_en[3] <= cmd_data[20]; bp_temp[3] <= cmd_data[21]; end
                  endcase
                  resp_status <= ST_OK;
                  resp_data   <= cmd_data;
                  pst         <= P_TXL;
               end

               OP_BPCLR: begin
                  case (cmd_data[1:0])
                    2'd0: begin bp_en[0] <= 1'b0; bp_temp[0] <= 1'b0; end
                    2'd1: begin bp_en[1] <= 1'b0; bp_temp[1] <= 1'b0; end
                    2'd2: begin bp_en[2] <= 1'b0; bp_temp[2] <= 1'b0; end
                    default: begin bp_en[3] <= 1'b0; bp_temp[3] <= 1'b0; end
                  endcase
                  resp_status <= ST_OK;
                  resp_data   <= 32'h0;
                  pst         <= P_TXL;
               end

               OP_BPCTL: begin
                  resp_status <= ST_OK;
                  case (cmd_addr[1:0])
                    2'd0: resp_data <= {29'h0, bp_temp[0], bp_en[0], bp_type[0]};
                    2'd1: resp_data <= {29'h0, bp_temp[1], bp_en[1], bp_type[1]};
                    2'd2: resp_data <= {29'h0, bp_temp[2], bp_en[2], bp_type[2]};
                    default: resp_data <= {29'h0, bp_temp[3], bp_en[3], bp_type[3]};
                  endcase
                  pst <= P_TXL;
               end

               OP_BPADDR: begin
                  resp_status <= ST_OK;
                  case (cmd_addr[1:0])
                    2'd0: resp_data <= bp_addr[0];
                    2'd1: resp_data <= bp_addr[1];
                    2'd2: resp_data <= bp_addr[2];
                    default: resp_data <= bp_addr[3];
                  endcase
                  pst <= P_TXL;
               end

               OP_LB: begin
                  if (!debug_stop) begin
                     resp_status <= ST_NOT_HALT;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else begin
                     b_we        <= 1'b0;
                     b_addr      <= cmd_addr;
                     b_wdata     <= 32'h0;
                     b_byte_en   <= 4'hF;
                     b_start     <= 1'b1;
                     pst         <= P_LBW;
                  end
               end

               OP_SB: begin
                  if (!debug_stop) begin
                     resp_status <= ST_NOT_HALT;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else begin
                     b_we        <= 1'b1;
                     b_addr      <= cmd_addr;
                     b_wdata     <= {4{cmd_data[7:0]}};
                     b_byte_en   <= 4'b0001;
                     b_start     <= 1'b1;
                     pst         <= P_SB_S;
                  end
               end

               OP_BW: begin
                  if (!debug_stop) begin
                     resp_status <= ST_NOT_HALT;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else if (cmd_data == 32'h0) begin
                     resp_status <= ST_BAD_ADDR;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else begin
                     bcnt      <= 32'h0;
                     bgood     <= 32'h0;
                     b_bad     <= 1'b0;
                     b_badst   <= ST_OK;
                     bsum      <= 16'h0;
                     burst_len <= cmd_data;
                     pst       <= P_RXL;
                  end
               end

               OP_BR: begin
                  if (!debug_stop) begin
                     resp_status <= ST_NOT_HALT;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else if (cmd_data == 32'h0) begin
                     resp_status <= ST_BAD_ADDR;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else begin
                     s_isreg  <= 1'b0;
                     s_addr   <= cmd_addr;
                     s_left   <= cmd_data;
                     s_sum    <= 8'h0;
                     s_status <= ST_OK;
                     s_stream <= 1'b1;
                     resp_status <= ST_OK;
                     resp_data   <= {16'h0, cmd_data[15:0]};
                     pst         <= P_TXL;
                  end
               end

               OP_REGDMP: begin
                  if (cmd_data == 32'h0) begin
                     resp_status <= ST_BAD_ADDR;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else if ((cmd_addr + cmd_data) > 32'h30) begin
                     // 窗口只有 0x00-0x1F 和 0x20-0x2F，**整段**必须落在里面
                     //   （精确边界检查）
                     resp_status <= ST_BAD_ADDR;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else if (cmd_addr < 32'h10 && !debug_stop) begin
                     // 窗口含通用寄存器 ⇒ 只能停机导（同 OP_RREG 的理由）
                     resp_status <= ST_NOT_HALT;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else begin
                     s_isreg  <= 1'b1;
                     s_widx   <= cmd_addr[7:0];
                     s_boff   <= 2'h0;
                     s_left   <= {cmd_data[29:0], 2'b00};   // 字数 → 字节数
                     s_sum    <= 8'h0;
                     s_status <= ST_OK;
                     s_stream <= 1'b1;
                     resp_status <= ST_OK;
                     resp_data   <= {16'h0, cmd_data[13:0], 2'b00};
                     pst         <= P_TXL;
                  end
               end

               default: begin
                  resp_status <= ST_BAD_OP;
                  resp_data   <= 32'h0;
                  pst         <= P_TXL;
               end
             endcase
          end

          P_RREG: begin
             // dbg_idx 上一拍设好，但 BSRAM 读口是同步的：这一拍地址才刚摆上，
             // rd1_r 里还是上一拍的旧值 —— 再等一拍才取值。见 P_RREGR。
             pst         <= P_RREGR;
          end

          P_RREGR: begin
             // 地址已经在上一拍稳定，同步读口的值这一拍有效
             resp_status <= ST_OK;
             resp_data   <= dbg_state;
             pst         <= P_TXL;
          end

          P_WRW: begin
             // 写脉冲在这一拍发出去。写口和读口共用 BSRAM 的端口 A，而
             //   WRITE_MODE=0（no_change）回读出来的是**写之前**的旧值，
             //   所以要么再等一拍（P_WRR / P_WRR2），要么读到旧值。
             //   （原先这里直接 `resp_data <= dbg_state`，表现是 WREG 回读恒 0。）
             pst <= P_WRR;
          end

          P_WRR: begin
             // 写入已经落地，但同步读口这一拍拿到的还是写脉冲那一拍的旧值
             pst <= P_WRR2;
          end

          P_WRR2: begin
             // dbg_idx 仍是同一个索引，端口 A 这一拍读的就是新值
             resp_status <= ST_OK;
             resp_data   <= dbg_state;
             pst         <= P_TXL;
          end

          P_SETP: begin
             // dbg_pc_we / dbg_mcrst 已经在 P_EXEC 那一拍发出去，这里撤掉
             resp_status <= ST_OK;
             resp_data   <= 32'h0;
             pst         <= P_TXL;
          end

          P_WSTOP: begin
             if (rm == RM_STOP) begin
                resp_status <= ST_OK;
                resp_data   <= {16'h0, stop_code, stop_reason};
                evt_pending <= 1'b0;    // 已经阻塞式回报了，不要再发异步帧
                pst         <= P_TXL;
             end
          end

          P_LBW: if (b_done) begin
             b_start <= 1'b0;
             if (b_nodev) begin
                resp_status <= ST_BAD_ADDR;
                resp_data   <= 32'h0;
             end else if (b_viol) begin
                resp_status <= ST_OWN;
                resp_data   <= 32'h0;
             end else begin
                resp_status <= ST_OK;
                resp_data   <= {24'h0, b_rdata[7:0]};
             end
             pst <= P_TXL;
          end

          P_SB_S: if (b_done) begin
             b_start <= 1'b0;
             if (b_nodev) begin
                resp_status <= ST_BAD_ADDR;
                resp_data   <= 32'h0;
             end else if (b_viol) begin
                resp_status <= ST_OWN;
                resp_data   <= 32'h0;
             end else begin
                resp_status <= ST_OK;
                resp_data   <= {24'h0, cmd_data[7:0]};
             end
             pst <= P_TXL;
          end

          P_RXL: begin
             if (tmo_hit) begin
                resp_status <= ST_TMO;
                resp_data   <= {bgood[15:0], bsum};
                pst         <= P_TXL;
             end else if (rx_valid) begin
                b_we      <= 1'b1;
                b_addr    <= cmd_addr + bcnt;
                b_wdata   <= {4{rx_data}};
                b_byte_en <= 4'b0001;
                b_start   <= 1'b1;
                bsum      <= bsum + {8'h0, rx_data};
                pst       <= P_RXW;
             end
          end

          P_RXW: if (b_done) begin
             b_start <= 1'b0;
             b_bad   <= b_bad | b_nodev | b_viol;
             b_badst <= b_nodev ? ST_BAD_ADDR : (b_viol ? ST_OWN : b_badst);
             if (b_nodev || b_viol) bgood <= bgood;
             else                   bgood <= bgood + 32'd1;
             bcnt <= bcnt_next[31:0];
             if (bcnt_next[31:0] == burst_len) begin
                if (b_bad | b_nodev | b_viol) begin
                   resp_status <= b_nodev ? ST_BAD_ADDR
                                          : (b_viol ? ST_OWN : b_badst);
                end else
                   resp_status <= ST_OK;
                resp_data <= {(b_nodev || b_viol ? bgood[15:0] : bcnt_next[15:0]), bsum};
                pst       <= P_TXL;
             end else
                pst <= P_RXL;
          end

          //---------------- 流式读（BURST_R / REGDMP 共用）----------------
          P_STRM: begin
             if (s_left == 32'h0) begin
                pst <= P_STRT0;
             end else if (s_isreg) begin
                dbg_idx <= s_widx;      // 状态字：先换索引，下一拍取值
                pst     <= P_STRMR;
             end else begin
                b_we      <= 1'b0;
                b_addr    <= s_addr;
                b_byte_en <= 4'hF;
                b_start   <= 1'b1;
                pst       <= P_STRMD;
             end
          end

          P_STRMR: begin
             // P_STRM 那一拍才把 dbg_idx 换掉，而 BSRAM 读口是同步的 ——
             // 这一拍 dbg_state 还是上一个索引的值，再等一拍（P_STRMR2）。
             pst      <= P_STRMR2;
          end

          P_STRMR2: begin
             // dbg_state 这一拍已经稳定
             s_cur    <= byte_sel(dbg_state, s_boff);
             tx_data  <= byte_sel(dbg_state, s_boff);
             tx_start <= 1'b1;
             pst      <= P_STRMT;
          end

          P_STRMD: if (b_done) begin
             b_start <= 1'b0;
             if (b_nodev || b_viol) begin
                // 中途遇到坏地址：这一字节记 0 并置粘滞状态，全部发完再在尾字节报
                s_status <= b_nodev ? ST_BAD_ADDR : ST_OWN;
                s_cur    <= 8'h00;
                tx_data  <= 8'h00;
             end else begin
                s_cur   <= b_rdata[7:0];
                tx_data <= b_rdata[7:0];
             end
             tx_start <= 1'b1;
             pst      <= P_STRMT;
          end

          P_STRMT: if (tx_done) begin
             s_sum  <= s_sum + s_cur;
             s_left <= s_left - 32'd1;
             if (s_isreg) begin
                // 字内字节走完换下一个字
                s_addr <= s_addr + 32'd1;
                if (s_boff == 2'd3) begin
                   s_boff <= 2'd0;
                   s_widx <= s_widx + 8'd1;
                end else
                   s_boff <= s_boff + 2'd1;
             end else
                s_addr <= s_addr + 32'd1;
             pst <= P_STRM;
          end

          P_STRT0: begin
             tx_data  <= s_status;
             tx_start <= 1'b1;
             pst      <= P_STRT1;
          end

          P_STRT1: if (tx_done) begin
             tx_data  <= s_sum;
             tx_start <= 1'b1;
             pst      <= P_STRT2;
          end

          P_STRT2: if (tx_done) pst <= P_DONE;

          P_RSTW: begin
             if (rst_cnt == 8'h0) begin
                cpu_rst     <= 1'b0;
                resp_status <= ST_OK;
                resp_data   <= 32'h0;
                pst         <= P_TXL;
             end else
                rst_cnt <= rst_cnt - 8'h1;
          end

          P_TXL: begin
             txbuf[0] <= resp_status;
             txbuf[1] <= resp_data[7:0];
             txbuf[2] <= resp_data[15:8];
             txbuf[3] <= resp_data[23:16];
             txbuf[4] <= resp_data[31:24];
             txbuf[5] <= rsum;
             tcnt     <= 4'h0;
             pst      <= P_TXD;
          end

          P_TXD: if (!tx_busy) begin
             tx_data  <= txbuf[tcnt];
             tx_start <= 1'b1;
             pst      <= P_TXW;
          end

          P_TXW: if (tx_done) pst <= P_TXN;

          P_TXN: begin
             tcnt <= tcnt + 4'h1;
             if (tcnt == 4'd5)
                pst <= s_stream ? P_STRM : P_DONE;
             else
                pst <= P_TXD;
          end

          P_DONE: begin s_stream <= 1'b0; pst <= P_WAIT; end

          default: pst <= P_WAIT;
        endcase

        //---------------- 调试控制台：捞字符（P3.5）----------------
        //   放在 case **之后**：这样"同拍既被 CON 取走、又来了新字符"时，
        //   新字符留下（非阻塞赋值后面那条赢）。否则会丢一个字符。
        //
        //   ⚠ 必须认**上升沿**：csr_we 是微码控制字的一拍。主机若恰好在这一拍
        //     HALT，`ce` 冻住后 csr_we 保持高电平，恢复时那个微码字会被再执行
        //     一次；不用边沿捕获就会把同一个字符发两遍（与 doc §7.4 的
        //     "在途事务重放"是同一类问题）。
        csr_iwe_r <= csr_iwe;
        if (con_push) begin
           if (con_pend && (con_drop != 16'hFFFF))
             con_drop <= con_drop + 16'd1;
           con_byte <= csr_iwd;
           con_pend <= 1'b1;
        end
     end

endmodule
