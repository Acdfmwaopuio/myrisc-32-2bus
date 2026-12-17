module dma_ctrl #(
   parameter data_digits = 32,
   parameter data_bytes  = 4
)(
   input                         clk,
   input                         rst,

   // 寄存器从机口（CPU 侧；本原型里由 tb 直接驱动）
   input                         req_valid,
   input                         req_we,
   input [data_digits-1:0]       req_addr,
   input [data_digits-1:0]       req_wdata,
   output reg [data_digits-1:0]  req_rdata,
   output wire                   req_ready,
   output wire                   req_done,

   // 总线主机口（搬运侧；本原型里接 tb 的小译码器）
   output wire                   m_req_valid,
   output wire                   m_req_we,
   output wire [data_digits-1:0] m_req_addr,
   output wire [data_digits-1:0] m_req_wdata,
   output wire [data_bytes-1:0]  m_req_byte_en,
   input                         m_req_ready,
   input                         m_req_done,
   input [data_digits-1:0]       m_req_rdata,

   // 状态 / 中断
   output wire                   irq,
   input                         perr,    // 被总线拒绝（新北桥的违规响应）
   output wire                   busy
);

   /* 寄存器偏移（0x00-0x1C，正好铺满 8 个字的控制块） */
   localparam [2:0] R_SRC  = 3'd0,
                    R_DST  = 3'd1,
                    R_LEN  = 3'd2,
                    R_CTL  = 3'd3,
                    R_STAT = 3'd4,
                    R_SINC = 3'd5,
                    R_DINC = 3'd6,
                    R_CNT  = 3'd7;   // 只读：已完成的传输次数（cur_cnt）

   reg [31:0] r_src, r_dst, r_len, r_sinc, r_dinc;

   reg        ctl_en, ctl_irq_en, ctl_cyclic;
   reg [1:0]  ctl_width;

   reg        st_done, st_err, st_err_kind;

   // 软件请求脉冲：只在"写 CTL 那一拍之后的一拍"为 1，然后自动撤掉。
   // 这样 FSM 只需要看脉冲，不需要"清请求位"的反馈回路，
   // 也就不会出现"软件写和 FSM 写抢同一个寄存器"的多驱动。
   reg        start_req, abort_req;

   // in_txn：本从机处于写事务中（比 req_valid 晚一拍落下），用于 W1C 保护
   reg        in_txn;

   assign req_ready = 1'b1;      // 单周期从机
   assign req_done  = req_valid; // done 与事务绑定（不要写成恒 1）

   wire wr_ok = req_valid && req_we && !in_txn;

   /* 运行期影子寄存器（启动时从寄存器快照，搬运期间不受软件影响） */
   reg [31:0] cur_src, cur_dst, cur_cnt, data_temp;
   reg [31:0] cur_sinc, cur_dinc;
   reg [1:0]  cur_width;
   reg        cur_cyclic;

   /* 状态机 */
   localparam [2:0] S_IDLE    = 3'd0,
                    S_RD_RDY  = 3'd1,
                    S_RD_WAIT = 3'd2,
                    S_WR_RDY  = 3'd3,
                    S_WR_WAIT = 3'd4;

   reg [2:0] state;

   assign busy = (state != S_IDLE);
   assign irq  = st_done & ctl_irq_en;

   // 步进：补码加法，最高位为 1 自然就是往低地址走
   //   两个 32 位加法器就是这一整套"自定义步长"的全部硬件代价。
   //   （曾经的"固定/自增"两个 1 位开关被它们取代：inc=0 就是固定。）
   wire [31:0] src_next = cur_src + cur_sinc;
   wire [31:0] dst_next = cur_dst + cur_dinc;

   // 每次传输写哪几个字节（窗口语义：第 k 个字节 -> req_addr+k）
   reg [3:0] byte_en;
   always @(*)
     case (cur_width)
       2'd0:    byte_en = 4'b0001;
       2'd1:    byte_en = 4'b0011;
       default: byte_en = 4'b1111;
     endcase

   /* 主机口（组合驱动：地址/使能在 *_RDY 阶段就要摆好，否则白等一拍） */
   wire in_wr_phase = (state == S_WR_RDY) || (state == S_WR_WAIT);

   assign m_req_valid   = (state == S_RD_WAIT) || (state == S_WR_WAIT);
   assign m_req_we      = (state == S_WR_WAIT);
   assign m_req_addr    = in_wr_phase ? cur_dst : cur_src;
   assign m_req_wdata   = data_temp;
   assign m_req_byte_en = byte_en;

   always @(posedge clk) begin
      if (rst) begin
         r_src <= 32'h0; r_dst <= 32'h0; r_len <= 32'h0;
         r_sinc <= 32'h0; r_dinc <= 32'h0;
         ctl_en <= 1'b0; ctl_irq_en <= 1'b0; ctl_cyclic <= 1'b0;
         ctl_width <= 2'd0;
         st_done <= 1'b0; st_err <= 1'b0; st_err_kind <= 1'b0;
         start_req <= 1'b0; abort_req <= 1'b0;
         in_txn <= 1'b0;
         state <= S_IDLE;
         cur_src <= 32'h0; cur_dst <= 32'h0; cur_cnt <= 32'h0; data_temp <= 32'h0;
         cur_sinc <= 32'h0; cur_dinc <= 32'h0;
         cur_width <= 2'd0; cur_cyclic <= 1'b0;
      end else begin
         // 0) in_txn 跟拍
         in_txn <= req_valid;

         // 1) 软件写寄存器（请求脉冲默认撤掉，只在写那一拍之后拉高）
         start_req <= 1'b0;
         abort_req <= 1'b0;

         if (wr_ok) begin
            case (req_addr[4:2])
              R_SRC:  r_src  <= req_wdata;
              R_DST:  r_dst  <= req_wdata;
              R_LEN:  r_len  <= req_wdata;
              R_SINC: r_sinc <= req_wdata;
              R_DINC: r_dinc <= req_wdata;
              R_CTL: begin
                 ctl_en      <= req_wdata[0];
                 ctl_irq_en  <= req_wdata[1];
                 ctl_cyclic  <= req_wdata[2];
                 ctl_width   <= req_wdata[4:3];
                 // en=1 -> 启动脉冲；en=0 -> 中止脉冲
                 start_req   <=  req_wdata[0];
                 abort_req   <= ~req_wdata[0];
              end
              R_STAT: begin
                 if (req_wdata[1]) st_done <= 1'b0;   // W1C
                 if (req_wdata[2]) st_err  <= 1'b0;   // W1C
              end
              default: ;
            endcase
         end

         // 2) 状态机
         if (busy && perr) begin
            // 被总线拒绝：中止 + 报错（不静默继续）
            state       <= S_IDLE;
            st_err      <= 1'b1;
            st_err_kind <= 1'b0;
         end else if (busy && abort_req) begin
            // 软件中止：停下，不置 done（软件自己知道它中止了）
            state <= S_IDLE;
         end else case (state)

           S_IDLE: begin
              if (start_req) begin
                 // 启动即清零进度：空搬运也要清（否则 +0x1C 会留在上一笔的旧值，
                 // 软件没法用"空搬运"把进度归零）。分支里两边都写，别只写一边。
                 cur_cnt <= 32'd0;
                 if (r_len == 32'd0) begin
                    // 空搬运：不产生任何总线事务，立即完成
                    st_done <= 1'b1;
                 end else begin
                    cur_src    <= r_src;
                    cur_dst    <= r_dst;
                    cur_sinc   <= r_sinc;
                    cur_dinc   <= r_dinc;
                    cur_width  <= ctl_width;
                    cur_cyclic <= ctl_cyclic;
                    state      <= S_RD_RDY;
                 end
              end
           end

           // 等从机 ready（刚撤过 valid 的从机要一拍才回 IDLE）
           S_RD_RDY: if (m_req_ready) state <= S_RD_WAIT;

           // 抬 valid 读；done 时把窗口数据收下来
           S_RD_WAIT: if (m_req_done) begin
              data_temp <= m_req_rdata;
              state     <= S_WR_RDY;
           end

           S_WR_RDY: if (m_req_ready) state <= S_WR_WAIT;

           // 抬 valid 写；done 时决定"下一笔 / 收工 / 重装"
           S_WR_WAIT: if (m_req_done) begin
              if (cur_cnt + 32'd1 == r_len) begin
                 st_done <= 1'b1;
                 if (cur_cyclic) begin
                    // 一轮结束：重装指针，接着来（每轮都置一次 done）
                    cur_src <= r_src;
                    cur_dst <= r_dst;
                    cur_cnt <= 32'd0;
                    state   <= S_RD_RDY;
                 end else begin
                    state <= S_IDLE;
                 end
              end else begin
                 cur_cnt  <= cur_cnt + 32'd1;
                 // 补码步长：inc 为 0 就是"不动"，不需要额外的开关
                 cur_src  <= src_next;
                 cur_dst  <= dst_next;
                 state    <= S_RD_RDY;
              end
           end

           default: state <= S_IDLE;
         endcase
      end
   end

   /* 寄存器回读（组合；主机在 done 那拍采样） */
   always @(*) begin
      case (req_addr[4:2])
        R_SRC:  req_rdata = r_src;
        R_DST:  req_rdata = r_dst;
        R_LEN:  req_rdata = r_len;
        R_CTL:  req_rdata = {27'b0, ctl_width, ctl_cyclic, ctl_irq_en, ctl_en};
        R_STAT: req_rdata = {28'b0, st_err_kind, st_err, st_done, busy};
        R_SINC: req_rdata = r_sinc;
        R_DINC: req_rdata = r_dinc;
        // 只读进度：**运行期可读**（寄存器口恒归 CPU，DMA 搬着的时候也能读）。
        // 用途：中止后据此算"搬了多少"，实现可续跑的时分复用；
        //       或运行中估算公平性。注意末笔不自增，见文件头说明。
        R_CNT:  req_rdata = cur_cnt;
        default:req_rdata = 32'h0;
      endcase
   end

endmodule
