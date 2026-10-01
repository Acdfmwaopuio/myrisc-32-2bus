//=============================================================================
// dbg.v —— 片上硬件调试模块（DM）
//
// 定位
// ----
//   把 tops/uart-mem 那个"UART 控内存"原型提拔成 SoC 内部的一个**第二总线主机**，
//   并补上"让 CPU 停住"的能力。本模块只做三件事：
//     1. 收/发带校验和的 UART 帧（链路层）
//     2. 以握手总线主机的身份读写内存（总线层）
//     3. 控制 CPU 时钟的停/走（执行控制）
//   不做：断点、单步、寄存器读写、微码写入、trace —— 那是后面的事。
//
// 为什么是"停时钟"而不是"拉复位"
// ------------------------------
//   拉复位会把 PC / 通用寄存器 / mpc 全清掉，只能"下载完从头跑"；
//   停时钟只冻结状态，可以"运行时把数据/程序改掉再原地继续"——这是本方案的目的。
//   本模块 debug_stop = 1 时，soc 里那句 `clk | debug_stop` 把 CPU 的时钟钳在 1。
//
//   停时钟在这里安全，靠三条（都写在 soc_v2.v 的例化处）：
//     a) 门控只加在 cpu 上；DM / 北桥 / 内存（宽 RAM + 适配器）全留在自由时钟上，
//        否则时钟一停 DM 自己动不了、RAM 也写不进去。
//     b) debug_stop 是本模块里由 clk 上升沿打出来的寄存器，它变化时 clk 已经是 1，
//        所以那个或门不产生毛刺，也不会让 CPU 多挨一个"早沿"。
//     c) 释放顺序：总线事务跑完（等 req_ready 回 1）之后才撤 debug_stop。
//        CPU 冻结时那笔 req_valid=1 的事务在恢复后会被"重放"，对内存是幂等的。
//
//   CPU 内部正负沿都在用（mcode_ctrl_v2 的 mpc 在 negedge、regf 用 ~clk、...）。
//   门控是"停在某个上升沿之后"，恢复时第一个沿正好是配对的下降沿，交替顺序不变，
//   状态既不丢也不会被重复应用。这也是它比"逻辑冻结"干净的地方：
//   div32/mul32 的 start 是组合函数（operate 来自被冻结的 ctrl_signal），
//   逻辑冻结拦不住它们，停时钟则连它们一起停住。
//
// 帧格式（与 tops/uart-mem 完全一致，小端）
// ----------------------------------------
//   请求 10 字节： op(1) | addr(4) | data(4) | sum(1)
//   响应  6 字节： status(1) | data(4) | sum(1)
//   sum = 帧内除 sum 自身以外所有字节之和 & 0xFF
//   帧首收到不属于已知 op 集合的字节就丢掉、留在帧首（重同步），
//   于是线上杂字节会被一个个吃掉，直到看见真正的 op。
//
// 命令集
// ------
//   0x00 PING      data = 0x0011_4514
//   0x10 LB        data = {24'h0, mem[addr]}
//   0x20 SB        data = {24'h0, 写入的那个字节}
//   0x30 HALT      停 CPU 时钟（状态保留），data = 0
//   0x31 RESUME    放开 CPU 时钟、原地继续，data = 0
//   0x32 RESET     CPU 复位并从 PC=0 重新跑，data = 0
//   0x40 BURST_W   addr=基址、data=长度；随后连续 len 个字节，DM 内部地址自增；
//                  响应 data = {写成功的字节数[15:0], 收到字节的 16 位累加和}。
//                  正常情况"写成功数"就等于 len，主机拿它跟本地镜像的字节数与
//                  校验和比对，就能发现丢字节/错字节。
//                  ⚠ 中途有字节落在未分配地址上（或设备被 DMA 占着）时，**不会
//                    提前中止** —— 它照常把 len 个字节全部收完，只是那几个不写，
//                    最后回 status=BAD_ADDR/ST_OWN 且"写成功数" < len。
//                    为什么必须是"收完"而不是"早点回响应"：主机是**一口气**把
//                    载荷发出来的，DM 要是先回了响应，剩下的载荷会在它回到
//                    P_WAIT 之后被当成**新命令帧的开头** —— 直接失步。
//                    （老版本靠一个 span 预检查保证"整个区间合法才开工"，
//                      所以不存在中途失败；现在判据交给北桥了，就得自己收干净。）
//                  整条命令仍是可整体重发的幂等操作：失败就从基址重发整条，
//                  **不要从中间续传**（自增地址本身不是幂等的）。
//
// 安全规则
// --------
//   * 所有碰总线的命令都要求 debug_stop == 1（否则回 ST_NOT_HALT），
//     免得主机脚本写错时跟正在跑的 CPU 抢总线。
//   * 地址**不自己判**"已分配"，交给北桥：DM 挂在主机口 0（就是 CPU 那个口，
//     debug_stop 时顶替 CPU），所以它继承 CPU 的访问权，**内存和 MMIO 一视同仁**。
//     每笔事务做完看北桥给的两个组合信号：
//        h0_nodev = 1 → 这个地址没命中任何设备（未分配）→ 回 ST_BAD_ADDR
//        h0_viol  = 1 → 设备存在但归 DMA 独占        → 回 ST_OWN
//     为什么不自己拿一个地址上界去猜：内存图是碎的（block0 16K + data1-4 各 4K
//     + 空洞 + 顶层 32K MMIO），任何"连续前缀"都是钝尺子；而且那等于把
//     north_bridge_v2.decode_addr() 那张表抄第二份 —— 改内存图时漏改一处就会
//     变成"下载成功但不跑"，正是最难查的故障。北桥的注释专门警告过这一点。
//   * 帧收了一半超时就静默丢弃（等主机重传）；流式块中途超时**必须**回 ST_TMO ——
//     主机在等响应，不回它就死等。丢一个字节会让 DM 一直等第 len 个字节，
//     这条超时是流式下载能自愈的前提。
//   * 背靠背字节：只有 P_WAIT / P_RXL 收字节，发响应和做总线事务期间到达的字节
//     直接丢掉（这就是停等协议要的流控）。一笔总线事务约 8~10 拍，115200 下一个
//     字节 100+ 拍，差一个数量级，所以 DM 不需要收字节 FIFO。
//=============================================================================
`timescale 1ns/1ps
module dbg
  #(
    parameter [15:0] RELOAD     = 16'd116,        // 位周期 = RELOAD+1 个 clk
    // 注意：这里**没有** RAM_LIMIT 之类的地址上界了。地址是否可用由
    // north_bridge_v2 的译码表当场判定（req_nodev / req_viol），
    // 所以内存和 MMIO 完全平等 —— 详见文件头的"安全规则"。
    // 字节间超时按**位周期数**给，不按 clk 拍数给：给拍数的话换个 RELOAD
    // （换个时钟或换个波特率）语义就变了，而且两端必须都 > 10 —— 一个字节是
    // 10 个位周期，小于它就会在"下一个字节还没收完"时误判超时。
    // （这条是踩出来的：原来按拍给 400，在 13.5MHz/115200 下只有 3.4 个位周期，
    //   连一个字节都跨不过去，帧永远收不满。）
    // 约束：TMO_*_BITS * (RELOAD+1) < 2^24（下面的计数器是 24 位）。
    //       正常配置差着两个数量级（116 位周期时最大 187200），够用。
    parameter [15:0] TMO_FRAME_BITS = 16'd16,      // 帧内：1.6 个字节时间
    parameter [15:0] TMO_BURST_BITS = 16'd1600,    // 流式块：160 个字节时间
                                                   // (13.5MHz/115200 下约 14ms，
                                                   //  够容忍主机侧 Python/USB 抖动)
    parameter [7:0]  RST_CYCLES = 8'd16           // RESET 命令保持复位的拍数
    )
  (
    input  clk,
    input  rst,

    input  uart_rx,
    output uart_tx,

    // 执行控制：交给 soc 去门控 CPU 时钟 / 进 CPU 复位
    output reg         debug_stop,   // 1 = CPU 时钟被钳在 1（状态保留）
    output reg         cpu_rst,      // 1 = CPU 复位（自由时钟域，要有沿才生效）

    // 握手总线主机口
    output wire        req_valid,
    output wire        req_we,
    output wire [31:0] req_addr,
    output wire [31:0] req_wdata,
    output wire [3:0]  req_byte_en,
    input              req_ready,
    input              req_done,
    input       [31:0] req_rdata,

    // 本笔事务的结果（来自 north_bridge_v2，组合、与 req_addr 同拍有效）：
    //   req_nodev = 地址没命中任何设备（未分配）
    //   req_viol  = 设备存在但归 DMA 独占
    // 两者都为 0 才是真成功。DM 在 req_done 那一拍和 req_rdata 一起锁存它们。
    input              req_nodev,
    input              req_viol
   );

   //========================================================================
   // 命令 / 状态码
   //========================================================================
   localparam [7:0] OP_PING   = 8'h00,
                    OP_LB     = 8'h10,
                    OP_SB     = 8'h20,
                    OP_HALT   = 8'h30,
                    OP_RESUME = 8'h31,
                    OP_RESET  = 8'h32,
                    OP_BW     = 8'h40;

   localparam [7:0] ST_OK       = 8'h00,
                    ST_SUM_ERR  = 8'h01,
                    ST_BAD_OP   = 8'h02,
                    ST_TMO      = 8'h03,
                    ST_BAD_ADDR = 8'h04,
                    ST_NOT_HALT = 8'h05,
                    // 地址确实译码到了设备，但那个设备这会儿归 DMA 独占。
                    // 和 ST_BAD_ADDR 分开报，是因为"你写错地址了"和"这块现在
                    // 不归你"排查方向完全不同（后者要等 DMA 搬完或先写 OWN 收回）。
                    ST_OWN      = 8'h06;

   localparam [31:0] PING_MAGIC = 32'h0011_4514;

   // 帧首重同步用的"已知 op"表。与下面 P_EXEC 的 case 分支一一对应。
   function known_op;
      input [7:0] op;
      begin
         known_op = (op == OP_PING) || (op == OP_LB)  || (op == OP_SB) ||
                    (op == OP_HALT) || (op == OP_RESUME) || (op == OP_RESET) ||
                    (op == OP_BW);
      end
   endfunction

   //========================================================================
   // 链路：TX 用自由发送的标准实现，RX 用自由运行的标准实现
   //   （输出/采样都关在寄存器里；devices/std-uart 那份已在板上验证）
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
   // 帧组装（与协议状态机解耦：字节一到就累加/计数，按到达次序存进数组）
   //
   //   sh[i] 的下标直接就是"第几个到达的字节"，于是
   //     sh[0]    = op
   //     sh[1..4] = addr 的 4 个字节，sh[1] 是先到的那一个 = addr[7:0]
   //     sh[5..8] = data 的 4 个字节，sh[5] 是先到的那一个 = data[7:0]
   //     sh[9]    = sum
   //   拼回就是"后到的字节在高位"，与线上小端序一一对应，不用反着读位选。
   //========================================================================
   reg  [7:0] sh [0:9];
   reg  [3:0] fcnt;
   reg  [7:0] sum_acc;
   reg        frame_ready;

   reg  [7:0] cmd_op;
   reg  [31:0] cmd_addr, cmd_data;

   reg  [7:0] resp_status;
   reg  [31:0] resp_data;

   // 响应字节按"发送次序"存：txbuf[0]=status ... txbuf[5]=sum
   reg  [7:0] txbuf [0:5];
   reg  [3:0] tcnt;

   wire [7:0] rsum = resp_status + resp_data[7:0] + resp_data[15:8]
                   + resp_data[23:16] + resp_data[31:24];

   //========================================================================
   // 总线事务 FSM
   //   等 ready -> 拉 valid -> 等 done(此刻锁 rdata) -> 撤 valid -> 等 ready 回 1
   //   时序与 tops/uart-mem/uart_mem_core.v 里那套一致（已在板上验证）。
   //   撤 valid 之后必须等从机回到 ready：hsb_ram 的
   //     st_done: if(!req_valid) status = st_ready;   （handshake_bus_ram_64K.v:57）
   //   否则它一直卡在 st_done，下一笔事务永远进不去。
   //========================================================================
   localparam BS_IDLE = 2'd0, BS_WAIT = 2'd1, BS_DROP = 2'd2;

   reg  [1:0] bstate;
   reg        b_start;      // 命令层抬起，事务完成后由命令层撤掉
   reg        b_done;       // 一拍脉冲
   reg  [31:0] b_rdata;
   reg        b_we;
   reg  [31:0] b_addr, b_wdata;
   reg  [3:0]  b_byte_en;
   // 本笔事务的结果，和 b_rdata 同拍锁存（都只在 done 那拍有效）
   reg        b_nodev;      // 地址未分配
   reg        b_viol;       // 设备归 DMA 独占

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
        b_done <= 1'b0;                 // 默认是脉冲
        case (bstate)
          BS_IDLE : if (b_start && req_ready) bstate <= BS_WAIT;
          BS_WAIT : if (req_done) begin
                       // 这三样都只在 done 那拍有效，必须一起锁。
                       // req_nodev/req_viol 是组合信号，靠的是 DM 在整个
                       // BS_WAIT 期间一直举着 req_valid、且 b_addr 不变。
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
   // 协议状态机
   //========================================================================
   localparam [3:0] P_WAIT = 4'd0,   // 等一帧收全
                    P_CHECK= 4'd1,   // 校验 sum、抽 op/addr/data
                    P_EXEC = 4'd2,   // 分派
                    P_LBW  = 4'd3,   // 等 LB 事务完成
                    P_SBW  = 4'd4,   // 等 SB 事务完成
                    P_RXL  = 4'd5,   // BURST_W: 等下一个数据字节
                    P_RXW  = 4'd6,   // BURST_W: 等这一笔写事务完成
                    P_RSTW = 4'd7,   // RESET: 保持复位的倒计时
                    P_TXL  = 4'd8,   // 装响应帧
                    P_TXD  = 4'd9,   // 启动一个响应字节
                    P_TXW  = 4'd10,  // 等这个字节发完
                    P_TXN  = 4'd11,  // 下一个字节 / 结束
                    P_DONE = 4'd12;  // 清场，回 P_WAIT

   reg  [3:0]  pst;
   reg  [7:0]  rst_cnt;
   reg  [31:0] bcnt, burst_len;     // bcnt = 载荷**收到的**字节数（也是自增地址的偏移）
   reg  [31:0] bgood;               // 其中**真的写进去了**的字节数
   reg  [15:0] bsum;
   // 本笔 burst 里出现过坏地址：置粘滞，最后统一回报（见 P_RXW 的说明）
   reg         b_bad;
   reg  [7:0]  b_badst;

   wire [32:0] bcnt_next = {1'b0, bcnt} + 33'd1;

   // 只在"等帧"时收整帧。发响应/做总线事务期间到达的字节丢掉（停等流控）。
   wire frame_rx_en = (pst == P_WAIT);

   // ---- 字节间超时 ----
   //   帧收了一半：短超时，超了就静默丢帧等主机重传。
   //   流式块等下一个字节：长超时，要能容忍主机侧 Python/USB 的抖动，
   //   超了必须回 ST_TMO（主机在等响应）。
   //   阈值都以"位周期"为单位（见参数处的说明）：tmo_cnt 数的是 clk 拍，
   //   所以这里再乘上 (RELOAD+1) 换算成拍。
   wire [23:0] bit_ticks = {8'h0, RELOAD} + 24'd1;
   wire [23:0] tmo_max   = (pst == P_RXL) ? (TMO_BURST_BITS * bit_ticks)
                                          : (TMO_FRAME_BITS * bit_ticks);
   wire        tmo_armed = (pst == P_RXL) ||
                           ((pst == P_WAIT) && (fcnt != 4'h0));
   reg  [23:0] tmo_cnt;
   wire        tmo_hit   = tmo_armed && (tmo_cnt == tmo_max);

   always@(posedge clk)
     if (rst) tmo_cnt <= 24'h0;
     else if (!tmo_armed || rx_valid) tmo_cnt <= 24'h0;
     else if (tmo_cnt != tmo_max)     tmo_cnt <= tmo_cnt + 24'h1;

   // 从前这里有个 33 位的 span_end（base+len 防回绕）给 BURST_W 做区间预检查。
   // 现在不需要了：BURST_W 本来就是**逐字节独立事务**（P_RXL 每收一个字节就
   // 单独 b_start 一次），第一个坏地址自然会把事务打回错误，见 P_RXW。

   integer j;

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
        debug_stop  <= 1'b0;
        cpu_rst     <= 1'b0;
        for (j = 0; j < 10; j = j + 1) sh[j]    <= 8'h0;
        for (j = 0; j < 6;  j = j + 1) txbuf[j] <= 8'h0;
     end
     else begin
        // tx_start 必须是**严格的单拍脉冲**。抬起来之后一直保持到下一拍才撤的话，
        // 发送器发完回到空闲时 start 还是高的，会立刻重发同一个字节 ——
        // 现象是响应前面多出一个字节（见 devices/std-uart 顶部的说明）。
        tx_start    <= 1'b0;
        frame_ready <= 1'b0;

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

        // 清场：fcnt 归零后下一帧会从 sh[0] 逐字节覆盖，不用清 sh 数组。
        if (pst == P_DONE) begin
           fcnt    <= 4'h0;
           sum_acc <= 8'h0;
        end

        //---------------- 命令状态机 ----------------
        case (pst)
          P_WAIT: begin
             if (frame_ready) pst <= P_CHECK;
             else if (tmo_hit) begin
                // 收了一半超时：静默丢弃，让主机的重传从帧首重新开始
                fcnt    <= 4'h0;
                sum_acc <= 8'h0;
             end
          end

          P_CHECK: begin
             if (sum_acc == sh[9]) begin
                cmd_op   <= sh[0];
                // 后到的字节在高位 —— 与线上小端序一一对应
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

               OP_HALT: begin
                  // 门控 CPU 时钟：状态保留，可以原地继续
                  debug_stop  <= 1'b1;
                  resp_status <= ST_OK;
                  resp_data   <= 32'h0;
                  pst         <= P_TXL;
               end

               OP_RESUME: begin
                  // 此刻本模块不在总线事务中（在 P_EXEC），所以撤 debug_stop
                  // 不会把半笔事务留给恢复后的 CPU。
                  debug_stop  <= 1'b0;
                  resp_status <= ST_OK;
                  resp_data   <= 32'h0;
                  pst         <= P_TXL;
               end

               OP_RESET: begin
                  // 复位要有沿才生效，所以先放开时钟再保持 cpu_rst 若干拍
                  cpu_rst     <= 1'b1;
                  debug_stop  <= 1'b0;
                  rst_cnt     <= RST_CYCLES;
                  pst         <= P_RSTW;
               end

               OP_LB: begin
                  // 地址合不合法**不在这里判** —— 做完事务看北桥的
                  // req_nodev / req_viol（见 P_LBW / P_SBW）。这样内存和 MMIO 平等。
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
                  // 地址合不合法**不在这里判** —— 做完事务看北桥的
                  // req_nodev / req_viol（见 P_LBW / P_SBW）。这样内存和 MMIO 平等。
                  if (!debug_stop) begin
                     resp_status <= ST_NOT_HALT;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end else begin
                     // hsb_ram 的第 k 道 = mem[req_addr + k]（maddr = req_addr + k,
                     // we = req_byte_en[k]）。窗口从 req_addr 开始，所以被寻址的那个
                     // 字节**永远在第 0 道**：不要按 addr[1:0] 去选道。
                     // 值复制填满 4 道，这样不管选哪一道值都对。
                     b_we        <= 1'b1;
                     b_addr      <= cmd_addr;
                     b_wdata     <= {4{cmd_data[7:0]}};
                     b_byte_en   <= 4'b0001;
                     b_start     <= 1'b1;
                     pst         <= P_SBW;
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

               default: begin                    // 防呆：known_op 与上面分支一一对应
                  resp_status <= ST_BAD_OP;
                  resp_data   <= 32'h0;
                  pst         <= P_TXL;
               end
            endcase
          end

          P_LBW: if (b_done) begin
             b_start     <= 1'b0;
             // 窗口从 req_addr 开始，被寻址的字节在第 0 道，直接取低 8 位
             if (b_nodev) begin
                resp_status <= ST_BAD_ADDR;   // 这个地址没有设备
                resp_data   <= 32'h0;
             end else if (b_viol) begin
                resp_status <= ST_OWN;        // 设备在，但归 DMA 独占
                resp_data   <= 32'h0;
             end else begin
                resp_status <= ST_OK;
                resp_data   <= {24'h0, b_rdata[7:0]};
             end
             pst         <= P_TXL;
          end

          P_SBW: if (b_done) begin
             b_start     <= 1'b0;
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
             pst         <= P_TXL;
          end

          P_RXL: begin
             if (tmo_hit) begin
                // 主机在等响应，超时不能静默：回**已写成功**的字节数和收到的校验和
                resp_status <= ST_TMO;
                resp_data   <= {bgood[15:0], bsum};
                pst         <= P_TXL;
             end else if (rx_valid) begin
                b_we      <= 1'b1;
                b_addr    <= cmd_addr + bcnt;      // 地址自增
                b_wdata   <= {4{rx_data}};
                b_byte_en <= 4'b0001;
                b_start   <= 1'b1;
                bsum      <= bsum + {8'h0, rx_data};
                pst       <= P_RXW;
             end
          end

          // 逐字节写。⚠ 遇到坏地址**不中止**，只记下来、不写、继续收完 len 个字节 ——
          // 提前回响应会让主机还在发的剩余载荷落到 P_WAIT 之后被当成新帧开头。
          // 组合出"算上本拍"的值，免得为一个拍差多开一套中间态。
          P_RXW: if (b_done) begin
             b_start <= 1'b0;
             b_bad   <= b_bad | b_nodev | b_viol;
             b_badst <= b_nodev ? ST_BAD_ADDR : (b_viol ? ST_OWN : b_badst);
             if (b_nodev || b_viol) bgood <= bgood;            // 这一个没写进去
             else                   bgood <= bgood + 32'd1;
             bcnt <= bcnt_next[31:0];
             if (bcnt_next[31:0] == burst_len) begin
                if (b_bad | b_nodev | b_viol) begin
                   // 有坏地址：报出来，count 是**真的落下去**的字节数。
                   // ⚠ 落下去的那部分不回滚 —— BURST_W 打到 MMIO 上出错，可能留下
                   //   一个"配了一半"的外设。主机必须自己当心。
                   resp_status <= b_nodev ? ST_BAD_ADDR
                                          : (b_viol ? ST_OWN : b_badst);
                end else
                   resp_status <= ST_OK;
                resp_data <= {(b_nodev || b_viol ? bgood[15:0] : bcnt_next[15:0]), bsum};
                pst       <= P_TXL;
             end else
                pst <= P_RXL;
          end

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
             // 一次把 6 个响应字节按发送次序装好（小端：先发的在低下标）
             // resp_* 是在进入 P_TXL 的那一拍写好的，所以这拍读到的已经是本帧的值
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
             tx_data  <= txbuf[tcnt];        // 装字节并抬起 start（只这一拍）
             tx_start <= 1'b1;
             pst      <= P_TXW;
          end

          P_TXW: if (tx_done) pst <= P_TXN;

          P_TXN: begin
             tcnt <= tcnt + 4'h1;
             pst  <= (tcnt == 4'd5) ? P_DONE : P_TXD;
          end

          P_DONE: pst <= P_WAIT;

          default: pst <= P_WAIT;
        endcase
     end

endmodule
