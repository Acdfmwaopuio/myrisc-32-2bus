//=============================================================================
// ram_win_adapter.v -- "窗口语义" 适配器：把字节串行 RAM 的总线语义
//                      映射到字宽(32bit) RAM 上
//
// 为什么需要它
// ------------
// 现有 handshake_bus_ram_64K.v 是**字节寻址 + 4 拍走查**，它对外的语义是：
//   * 读：返回从 req_addr 起的 4 个字节，按小端装进 req_rdata[7:0..31:24]
//         （注意是"以 req_addr 为起点的窗口"，不是"对齐字"）
//   * 写：req_byte_en[k]=1 时，把 req_wdata[8k+7:8k] 写到字节地址 req_addr+k
//   * req_addr[1:0] 只是字节指针，不参与对齐 —— 所以非对齐访问天然可用
//
// 字宽 RAM 是按构造对齐的（mem[addr>>2] 是一个固定的 4 字节组），
// 所以必须有一层适配器把上面那套"窗口"语义重新做出来，CPU 和微码才能不变。
//
// 映射（off = req_addr[1:0], idx = req_addr>>2；A = mem[idx], B = mem[idx+1]）
// ---------------------------------------------------------------------------
//   读：window = {A,B} 里从 off 开始的 4 个字节
//         off==0 : A
//         off!=0 : (A >> 8*off) | (B << (32-8*off))
//   写：把 req_wdata/req_byte_en 按 off 拆到两个字
//         strb_A  = req_byte_en << off          wdata_A = req_wdata << 8*off
//         strb_B  = req_byte_en >> (4-off)      wdata_B = req_wdata >> (32-8*off)
//
// 时序
// ----
//   off==0 : 1 次字访问  -> valid 后 2 拍 done（RAM 读是寄存输出）
//   off!=0 : 2 次字访问  -> valid 后 3 拍 done
//   写：只有 strb_B!=0 时才需要第二次访问（偏移处写单字节只走一次）
//   对比旧实现：任何一次访问都是 4 拍字节走查 + 握手 ≈ 8 拍。
//
// 与旧实现的协议细节刻意保持一致
// ------------------------------
//   * req_ready 只在 IDLE 拉高
//   * req_done 是**电平**（不是脉冲）：进 DONE 后一直保持，直到主机撤 req_valid
//     —— 对应旧实现 handshake_bus_ram_64K.v:57 的 `st_done: if(!req_valid)`
//   * 主机必须：等 ready -> 抬 valid -> 等 done(此刻收 rdata) -> 撤 valid -> 等 ready
//=============================================================================
module ram_win_adapter #(
   parameter AW = 11,                      // 字地址位宽（默认 2048 字 = 8KB）
   parameter INIT = 0                      // 透传给 wide_ram：1 = 载入程序镜像
)(
   input               clk,
   input               rst,

   // ---- 总线侧：与 handshake_bus_ram_64K.v 的从机口完全一致 ----
   input               req_valid,
   input               req_we,             // 1=写，0=读
   input [3:0]         req_byte_en,        // 字节使能（写用；读时 CPU 也拿它做掩码）
   input [31:0]        req_addr,           // **字节**地址
   input [31:0]        req_wdata,
   output              req_ready,
   output              req_done,
   output [31:0]       req_rdata
);

   // ---- 地址拆分 ----
   wire [1:0]    off = req_addr[1:0];
   wire [AW-1:0] idx = req_addr[AW+1:2];   // 字地址；高位截断，越界自然回卷

   // ---- 移位量：off 只有 3 档(8/16/24)，所以"桶形移位器"退化成 32 位 4:1 mux ----
   //   用 6 位宽：32 需要 6 位，写成 5'd32 会被截断成 0（虽然 32 在 mod 32 下
   //   等价于 0，结果碰巧也对，但别留这种靠巧合的写法）
   wire [5:0]    shl   = {off, 3'b000};    // 0 / 8 / 16 / 24
   wire [5:0]    shr32 = 6'd32 - shl;      // 32 / 24 / 16 / 8

   // ---- 写侧：把字节使能与数据拆到 A / B ----
   wire [3:0]    strb_A  = req_byte_en << off;
   wire [31:0]   wdata_A = req_wdata  << shl;
   wire [3:0]    strb_B  = req_byte_en >> (4 - off);
   wire [31:0]   wdata_B = req_wdata  >> shr32;

   // 偏移处写单字节时 B 侧没有字节要写，可以省掉第二次访问
   wire          two     = (off != 2'd0) && (req_we ? (strb_B != 4'd0) : 1'b1);

   //========================================================================
   // 状态机：IDLE -> W1 -> (W2) -> DONE -> IDLE
   //   W1 那拍 ram_rdata 已经是 A；W2 那拍是 B
   //========================================================================
   localparam S_IDLE = 2'd0, S_W1 = 2'd1, S_W2 = 2'd2, S_DONE = 2'd3;

   reg [1:0]  state = S_IDLE;
   reg [31:0] ra = 32'h0;                  // A 字内容
   reg [31:0] rb = 32'h0;                  // B 字内容

   // 访问发射（组合）
   wire acc_first  = (state == S_IDLE) && req_valid;
   wire acc_second = (state == S_W1)   && two;

   wire          ram_en    = acc_first | acc_second;
   wire          ram_we    = req_we;
   wire [AW-1:0] ram_addr  = acc_second ? (idx + 1'b1) : idx;
   wire [3:0]    ram_strb  = acc_second ? strb_B  : strb_A;
   wire [31:0]   ram_wdata = acc_second ? wdata_B : wdata_A;
   wire [31:0]   ram_rdata;

   wide_ram #(.AW(AW), .INIT(INIT)) ram (
      .clk   (clk),
      .rst   (rst),
      .en    (ram_en),
      .we    (ram_we),
      .addr  (ram_addr),
      .strb  (ram_strb),
      .wdata (ram_wdata),
      .rdata (ram_rdata)
   );

   // ---- 总线侧输出 ----
   assign req_ready = (state == S_IDLE);
   assign req_done  = (state == S_DONE);
   // off==0 时走直通（移位器整条旁路），非对齐才拼 A/B
   assign req_rdata = (off == 2'd0) ? ra
                                   : ((ra >> shl) | (rb << shr32));

   always @(posedge clk) begin
      if (rst) begin
         state <= S_IDLE;
         ra    <= 32'h0;
         rb    <= 32'h0;
      end else begin
         case (state)
            S_IDLE: if (req_valid) state <= S_W1;

            S_W1: begin
               ra    <= ram_rdata;              // 这拍的 ram_rdata 是 A
               state <= two ? S_W2 : S_DONE;
            end

            S_W2: begin
               rb    <= ram_rdata;              // 这拍的 ram_rdata 是 B
               state <= S_DONE;
            end

            // 与旧实现一致：等主机撤 valid 才回 IDLE
            S_DONE: if (!req_valid) state <= S_IDLE;

            default: state <= S_IDLE;
         endcase
      end
   end

endmodule
