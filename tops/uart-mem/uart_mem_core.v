`timescale 1ns/1ps
module uart_mem_core
  #(
    parameter [15:0] RELOAD = 16'd233   // 位周期 = RELOAD+1 个 clk
    )
  (
   input  clk,
   input  rst,

   input  uart_rx,
   output uart_tx,

   // 系统总线（握手总线主机，接 hsb_ram）
   output wire         mem_valid,
   output wire         mem_we,
   output wire [31:0]  mem_addr,
   output wire [31:0]  mem_wdata,
   output wire [3:0]   mem_byte_en,
   input      [31:0]  mem_rdata,
   input               mem_ready,
   input               mem_done,

   output reg          rx_tog          // 诊断: 每收到一个字节翻转
   );

   /* 总线: 请求侧（换掉 TX 从机之后, 本模块只剩一个目标: 内存） */
   reg         b_we;
   reg  [31:0] b_addr;
   reg  [31:0] b_wdata;
   reg  [3:0]  b_byte_en;
   reg         b_go;

   localparam BS_IDLE = 2'd0, BS_WAIT = 2'd1, BS_DROP = 2'd2;

   reg  [1:0]  bs;
   reg         x_done;                 // 一拍脉冲
   reg  [31:0] x_rdata;

   wire        b_valid = (bs == BS_WAIT);

   assign mem_valid   = b_valid;
   assign mem_we      = b_we;
   assign mem_addr    = b_addr;
   assign mem_wdata   = b_wdata;
   assign mem_byte_en = b_byte_en;

   /* 链路: TX 用自由发送的标准实现（输出在寄存器里, 组合毛刺到不了引脚） */
   reg        tx_start;
   reg  [7:0] tx_data;
   wire       tx_busy;
   wire       tx_done;

   uart_tx_std_impl utx
     (
      .clk(clk), .rst(rst),
      .reload(RELOAD),
      .start(tx_start), .data(tx_data),
      .tx(uart_tx), .busy(tx_busy), .done(tx_done)
      );

   /* 链路: RX 用自由运行的接收器 */
   wire [7:0] rx_data;
   wire       rx_valid;

   uart_rx_std_impl brx
     (
      .clk(clk), .rst(rst), .rx(uart_rx),
      .reload(RELOAD),
      .data(rx_data), .valid(rx_valid)
      );

   localparam P_WAIT  = 4'd0,          // 等一帧收全
              P_CHECK = 4'd1,          // 校验 sum, 抽出 op/addr/data
              P_EXEC  = 4'd2,          // 按 op 执行
              P_LBD   = 4'd3,          // LB 事务完成
              P_SBD   = 4'd4,          // SB 事务完成
              P_TXL   = 4'd5,          // 装响应字节
              P_TXD   = 4'd6,          // 启动一个响应字节的发送
              P_TXN   = 4'd7,          // 下一个响应字节
              P_DONE  = 4'd8;          // 清场, 回 P_WAIT

   reg  [3:0]  pst;
   reg         p_wait;

   wire        rx_en = (pst == P_WAIT);

   reg  [7:0]  sh [0:9];
   reg  [3:0]  fcnt;
   reg  [7:0]  sum_acc;
   reg         frame_ready;

   integer     j;                       // 清 sh   数组用的循环变量
   integer     jtx;                     // 清 txbuf 数组用的循环变量

   wire        clr_frame = (pst == P_DONE);

   // 帧首重同步用的译码器: 看"刚收到的字节"
   wire rx_b_known;

   uart_instr_decd dec_rx (.op(rx_data), .known(rx_b_known));

   always @(posedge clk)
     if (rst) begin
        for (j = 0; j < 10; j = j + 1) sh[j] <= 8'h0;
        fcnt        <= 4'h0;
        sum_acc     <= 8'h0;
        frame_ready <= 1'b0;
        rx_tog      <= 1'b0;
     end else if (clr_frame) begin
        // sh 不用清: fcnt 归零后下一帧会从 sh[0] 逐字节覆盖到 sh[9],
        // 而 frame_ready 只在 sh[9] 写完那一拍才置起, 所以读到的永远是本帧的 10 个字节。
        fcnt        <= 4'h0;
        sum_acc     <= 8'h0;
        frame_ready <= 1'b0;
     end else begin
        frame_ready <= 1'b0;
        if (rx_en && rx_valid) begin
           rx_tog <= ~rx_tog;
           if (!(fcnt == 4'h0 && !rx_b_known)) begin
              // 帧首收到非已知 op 就丢掉(重同步); 否则按到达次序落位
              sh[fcnt] <= rx_data;
              if (fcnt == 4'h0)     sum_acc <= rx_data;
              else if (fcnt < 4'h9) sum_acc <= sum_acc + rx_data;
              fcnt    <= fcnt + 4'h1;
              if (fcnt == 4'h9) frame_ready <= 1'b1;
           end
        end
     end

   /* 命令字与响应 */
   reg  [7:0]  cmd_op;
   reg  [31:0] cmd_addr, cmd_data;

   reg  [7:0]  resp_status;
   reg  [31:0] resp_data;
   reg  [7:0]  txbuf [0:5];
   reg  [3:0]  tcnt;

   localparam ST_OK       = 8'h00,
              ST_SUM_ERR  = 8'h01,
              ST_BAD_OP   = 8'h02;

   localparam [31:0] PING_MAGIC = 32'h0011_4514;

   // 响应校验和: status + data 的 4 个字节
   wire [7:0] rsum = resp_status + resp_data[7:0] + resp_data[15:8]
                   + resp_data[23:16] + resp_data[31:24];

   always @(posedge clk)
     if (rst) begin
        bs      <= BS_IDLE;
        x_done  <= 1'b0;
        x_rdata <= 32'h0;
     end else begin
        x_done <= 1'b0;                 // 默认是脉冲
        case (bs)
          BS_IDLE : if (b_go && mem_ready) bs <= BS_WAIT;
          BS_WAIT : if (mem_done) begin
                       x_rdata <= mem_rdata;  // rdata 只在 done 那拍有效, 必须此刻锁
                       x_done  <= 1'b1;
                       bs      <= BS_DROP;
                    end
          BS_DROP : bs <= BS_IDLE;
          default : bs <= BS_IDLE;
        endcase
     end

   /* 协议状态机 */
   always @(posedge clk)
     if (rst) begin
        pst         <= P_WAIT;
        p_wait      <= 1'b0;
        b_we        <= 1'b0;
        b_addr      <= 32'h0;
        b_wdata     <= 32'h0;
        b_byte_en   <= 4'h0;
        b_go        <= 1'b0;
        tx_start    <= 1'b0;
        tx_data     <= 8'h0;
        cmd_op      <= 8'h0;
        cmd_addr    <= 32'h0;
        cmd_data    <= 32'h0;
        resp_status <= 8'h0;
        resp_data   <= 32'h0;
        for (jtx = 0; jtx < 6; jtx = jtx + 1) txbuf[jtx] <= 8'h0;
        tcnt        <= 4'h0;
     end
     else begin
        tx_start <= 1'b0;

        if (!p_wait) begin
           // 发起 / 立即状态
           case (pst)
             P_WAIT : if (frame_ready) pst <= P_CHECK; // 一直等, 不用走总线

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

             P_EXEC : begin
                case (cmd_op)
                  8'h00: begin                     // PING
                     resp_status <= ST_OK;
                     resp_data   <= PING_MAGIC;
                     pst         <= P_TXL;
                  end
                  8'h10: begin                     // LB
                     b_we<=1'b0; b_addr<=cmd_addr; b_wdata<=32'h0;
                     b_byte_en<=4'hF; b_go<=1'b1; p_wait<=1'b1;
                  end
                  8'h20: begin                     // SB
                     // 同理: 窗口从 req_addr 开始, 所以只要选中第 0 道就等于写 mem[addr]。
                     // 数值复制填满 4 道, 这样不管选哪一道值都对。
                     b_we<=1'b1; b_addr<=cmd_addr;
                     b_wdata<={4{cmd_data[7:0]}};
                     b_byte_en<=4'b0001;
                     b_go<=1'b1; p_wait<=1'b1;
                  end
                  default: begin                   // 防呆: known 集合与上面分支一一对应
                     resp_status <= ST_BAD_OP;
                     resp_data   <= 32'h0;
                     pst         <= P_TXL;
                  end
                endcase
             end

             P_LBD  : begin
                // 窗口从 req_addr 开始, 被寻址的字节在第 0 道, 直接取低 8 位
                resp_data   <= {24'h0, x_rdata[7:0]};
                resp_status <= ST_OK;
                pst         <= P_TXL;
             end

             P_SBD  : begin
                resp_status <= ST_OK;
                resp_data   <= {24'h0, cmd_data[7:0]};
                pst         <= P_TXL;
             end

             P_TXL  : begin
                // 一次把 6 个响应字节按发送次序装好（小端: 先发的在低下标）
                txbuf[0] <= resp_status;
                txbuf[1] <= resp_data[7:0];
                txbuf[2] <= resp_data[15:8];
                txbuf[3] <= resp_data[23:16];
                txbuf[4] <= resp_data[31:24];
                txbuf[5] <= rsum;
                tcnt     <= 4'h0;
                pst      <= P_TXD;
             end

             P_TXD  : begin
                tx_data  <= txbuf[tcnt];       // 装字节, 并抬起 start(只这一拍)
                tx_start <= 1'b1;
                p_wait   <= 1'b1;
             end
             P_TXN  : begin
                // 不用移位了: 下标 tcnt 自己往前走
                tcnt  <= tcnt + 4'h1;
                pst   <= (tcnt == 4'd5) ? P_DONE : P_TXD;
             end

             P_DONE : pst <= P_WAIT;           // clr_frame 在这一拍清帧寄存器

             default: pst <= P_WAIT;
           endcase
        end
        else if (x_done || tx_done) begin
           // 本次总线事务 / 本次发送完成, 迁移
           b_go   <= 1'b0;
           p_wait <= 1'b0;
           case (pst)
             P_EXEC  : pst <= (cmd_op == 8'h10) ? P_LBD : P_SBD;
             P_TXD   : pst <= P_TXN;           // 一个字节发完了
             default : pst <= P_WAIT;
           endcase
        end
     end

endmodule
