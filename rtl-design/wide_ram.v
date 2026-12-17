module wide_ram #(
   parameter AW = 11,                      // 字地址位宽：2^11 = 2048 字 = 8KB
   parameter INIT = 0                      // 1 = 上电从 /tmp/main_words.hex 载入程序
)(
   input             clk,
   input             rst,
   input             en,                   // 访问使能
   input             we,                   // 1=写，0=读
   input [AW-1:0]    addr,                 // 字地址（不是字节地址）
   input [3:0]       strb,                 // 字节选通
   input [31:0]      wdata,
   output reg [31:0] rdata
);

   localparam WORDS = (1 << AW);

   reg [31:0] mem [0:WORDS-1];

   integer i;
   initial begin
`ifdef sim
      for (i = 0; i < WORDS; i = i + 1)
        mem[i] = 32'h0000_0000;
`endif
`ifdef RAM_INIT
      if (INIT) $readmemh("/tmp/main_words.hex", mem);
`endif
   end

   // 读：寄存输出，一拍延迟
   always @(posedge clk) begin
      if (rst)                 rdata <= 32'h0;
      else if (en && !we)      rdata <= mem[addr];
   end

   // 写：字节选通
   always @(posedge clk) begin
      if (en && we) begin
         if (strb[0]) mem[addr][ 7: 0] = wdata[ 7: 0];
         if (strb[1]) mem[addr][15: 8] = wdata[15: 8];
         if (strb[2]) mem[addr][23:16] = wdata[23:16];
         if (strb[3]) mem[addr][31:24] = wdata[31:24];
      end
   end

endmodule
