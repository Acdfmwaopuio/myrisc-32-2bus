`timescale 1ns / 1ps

module hsb_sdram_win #(
    parameter data_digits = 32,
    parameter ADDR_W      = 23
)(
    input  wire                       clk,
    input  wire                       rst,

    // 上游：握手总线从机口（**窗口语义**，与 ram_win_adapter 一致）
    input  wire                       req_valid,
    input  wire                       req_we,
    input  wire [data_digits-1:0]     req_addr,
    input  wire [data_digits-1:0]     req_wdata,
    input  wire [data_digits/8-1:0]   req_byte_en,
    output reg  [data_digits-1:0]     req_rdata,
    output wire                       req_ready,
    output wire                       req_done,
    output wire [1:0]                 status,

    // 下游：字级从机口（接 hsb_sdram）
    output wire                       w_valid,
    output wire                       w_we,
    output wire [ADDR_W-1:0]          w_addr,
    output wire [data_digits-1:0]     w_wdata,
    output wire [data_digits/8-1:0]   w_byte_en,
    input  wire [data_digits-1:0]     w_rdata,
    input  wire                       w_ready,
    input  wire                       w_done
);

   localparam S_IDLE  = 3'd0,   // 空闲：可以接单
              S_AREQ  = 3'd2,   // 第一笔字事务（A）
              S_BWAIT = 3'd3,   // A 完成、撤 valid 后等从机回 IDLE
              S_BREQ  = 3'd4,   // 第二笔字事务（B）
              S_DONE  = 3'd5;   // done 电平：保持到主机撤 req_valid
   //   ⚠ 没有 AWAIT 这个状态：req_ready 已经带 w_ready，锁存那一拍就是发 A 那一拍。
   //     但 S_BWAIT 不能省 —— A 完成后必须先撤 valid、等字级从机真回到 IDLE 才能发 B。

   reg [2:0]  state;

   // 请求现场（S_IDLE 那一拍锁存；req_* 按协议会保持到 done，锁存只是稳妥）
   reg        we_r;
   reg        two_r;              // 本笔要不要第二笔字事务
   reg [1:0]  off_r;
   reg [ADDR_W-1:0]   addr_A_r, addr_B_r;
   reg [data_digits-1:0] wdata_A_r, wdata_B_r;
   reg [data_digits/8-1:0] strb_A_r, strb_B_r;

   // 读回来的两个字 + 拼好的窗口
   reg [data_digits-1:0] A_r, B_r;

   /* 组合拆分（照抄 ram_win_adapter 的式子，一处没改） */
   wire [1:0]  off   = req_addr[1:0];
   wire [ADDR_W-3:0] idx    = req_addr[ADDR_W-1:2];      // 21 位字地址（8MB 窗口）
   wire [ADDR_W-3:0] idx_p1 = idx + 1'b1;                // 窗口内回卷

   wire [5:0]  shl   = {off, 3'b000};                    // 0 / 8 / 16 / 24
   wire [5:0]  shr32 = 6'd32 - shl;                      // 32 / 24 / 16 / 8
   //   用 6 位宽：32 需要 6 位。写成 5'd32 会被截成 0 —— mod 32 下结果碰巧也对，
   //   但不留这种靠巧合的写法（ram_win_adapter 的注释里记着同一条）。

   wire [data_digits-1:0]   wdata_A_c = req_wdata    << shl;
   wire [data_digits-1:0]   wdata_B_c = req_wdata    >> shr32;
   wire [data_digits/8-1:0] strb_A_c  = req_byte_en  << off;
   wire [data_digits/8-1:0] strb_B_c  = req_byte_en  >> (4 - off);
   wire [ADDR_W-1:0]        addr_A_c  = {idx,    2'b00};
   wire [ADDR_W-1:0]        addr_B_c  = {idx_p1, 2'b00};

   // 读：off != 0 必须读第二个字才能拼出窗口
   // 写：只有 strb_B 真的非 0 才需要碰第二个字（偏移处写单字节只走一次）
   wire two_c = (off != 2'd0) && (req_we ? (strb_B_c != {(data_digits/8){1'b0}}) : 1'b1);

   /* 下游（字级）驱动：S_IDLE 那拍用组合值（省一拍），其余用锁存值 */
   assign w_valid = (state == S_AREQ) || (state == S_BREQ) ||
                    ((state == S_IDLE) && req_valid && req_ready);
   assign w_we      = (state == S_IDLE) ? req_we : we_r;
   assign w_addr    = (state == S_BREQ) ? addr_B_r  :
                      (state == S_IDLE) ? addr_A_c  : addr_A_r;
   assign w_wdata   = (state == S_BREQ) ? wdata_B_r :
                      (state == S_IDLE) ? wdata_A_c : wdata_A_r;
   assign w_byte_en = (state == S_BREQ) ? strb_B_r  :
                      (state == S_IDLE) ? strb_A_c  : strb_A_r;

   assign status    = (state == S_DONE) ? 2'd2 :
                      (state == S_IDLE) ? 2'd0 : 2'd1;
   //   ⚠ 必须带上 w_ready：这不只是省一拍，而是保住「ready=1 ⇒ 设备现在就能开工」
   //     这条性质（下层在初始化 200us / 刷新窗口里 ready=0，上层就该报 ready=0，
   //     让主机停在 ready 握手上，而不是把事务吃进来干等）。
   assign req_ready = (state == S_IDLE) && w_ready;
   assign req_done  = (state == S_DONE);

   /* 主状态机 */
   always @(posedge clk)
     if (rst) begin
        state     <= S_IDLE;
        we_r      <= 1'b0;
        two_r     <= 1'b0;
        off_r     <= 2'd0;
        addr_A_r  <= {ADDR_W{1'b0}};
        addr_B_r  <= {ADDR_W{1'b0}};
        wdata_A_r <= {data_digits{1'b0}};
        wdata_B_r <= {data_digits{1'b0}};
        strb_A_r  <= {(data_digits/8){1'b0}};
        strb_B_r  <= {(data_digits/8){1'b0}};
        A_r       <= {data_digits{1'b0}};
        B_r       <= {data_digits{1'b0}};
        req_rdata <= {data_digits{1'b0}};
     end else
       case (state)
          S_IDLE:
            if (req_valid && req_ready) begin
               we_r      <= req_we;
               two_r     <= two_c;
               off_r     <= off;
               addr_A_r  <= addr_A_c;
               addr_B_r  <= addr_B_c;
               wdata_A_r <= wdata_A_c;
               wdata_B_r <= wdata_B_c;
               strb_A_r  <= strb_A_c;
               strb_B_r  <= strb_B_c;
               // req_ready 已经蕴含 w_ready，所以锁存这一拍就把 A 发出去
               state     <= S_AREQ;
            end

          S_AREQ:
            if (w_done) begin
               A_r   <= w_rdata;
               if (two_r) state <= S_BWAIT;
               else begin
                  // off==0 读：窗口就是 A 本身；写：req_rdata 给 0
                  req_rdata <= we_r ? {data_digits{1'b0}} : w_rdata;
                  state     <= S_DONE;
               end
            end

          /* 撤了 valid 之后，等字级从机回 IDLE 再发第二笔 */
          S_BWAIT: if (w_ready) state <= S_BREQ;

          S_BREQ:
            if (w_done) begin
               B_r   <= w_rdata;
               // 拼窗口：A 已锁存，B 就是这一拍回来的 w_rdata
               req_rdata <= we_r ? {data_digits{1'b0}} :
                            ((A_r >> shl) | (w_rdata << shr32));
               state <= S_DONE;
            end

          S_DONE: if (!req_valid) state <= S_IDLE;   // 等主机撤 valid

          default: state <= S_IDLE;
       endcase

endmodule
