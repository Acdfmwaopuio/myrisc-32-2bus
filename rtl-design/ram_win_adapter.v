module ram_win_adapter #(
   parameter AW = 11,                      // 字地址位宽（默认 2048 字 = 8KB）
   parameter INIT = 0                      // 透传给 wide_ram：1 = 载入程序镜像
)(
   input               clk,
   input               rst,

   // 总线侧：与 handshake_bus_ram_64K.v 的从机口完全一致
   input               req_valid,
   input               req_we,             // 1=写，0=读
   input [3:0]         req_byte_en,        // 字节使能（写用；读时 CPU 也拿它做掩码）
   input [31:0]        req_addr,           // **字节**地址
   input [31:0]        req_wdata,
   output              req_ready,
   output              req_done,
   output [31:0]       req_rdata
);

   // 地址拆分
   wire [1:0]    off = req_addr[1:0];
   wire [AW-1:0] idx = req_addr[AW+1:2];   // 字地址；高位截断，越界自然回卷

   // 移位量：off 只有 3 档(8/16/24)，所以"桶形移位器"退化成 32 位 4:1 mux
   //   用 6 位宽：32 需要 6 位，写成 5'd32 会被截断成 0（虽然 32 在 mod 32 下
   //   等价于 0，结果碰巧也对，但别留这种靠巧合的写法）
   wire [5:0]    shl   = {off, 3'b000};    // 0 / 8 / 16 / 24
   wire [5:0]    shr32 = 6'd32 - shl;      // 32 / 24 / 16 / 8

   // 写侧：把字节使能与数据拆到 A / B
   wire [3:0]    strb_A  = req_byte_en << off;
   wire [31:0]   wdata_A = req_wdata  << shl;
   wire [3:0]    strb_B  = req_byte_en >> (4 - off);
   wire [31:0]   wdata_B = req_wdata  >> shr32;

   // 偏移处写单字节时 B 侧没有字节要写，可以省掉第二次访问
   wire          two     = (off != 2'd0) && (req_we ? (strb_B != 4'd0) : 1'b1);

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

   // 总线侧输出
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
