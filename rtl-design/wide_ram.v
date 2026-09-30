//=============================================================================
// wide_ram.v -- 字宽(32bit)单口 RAM，字节选通，读为寄存输出（1 拍延迟）
//
// 与 lab/virt_sram_8k.v 同构，只是深度参数化、独立成一个可复用模块。
// 语义（与 Gowin BSRAM 的原生几何一致：512x36 / 2048x9 都是 18Kb 一块）：
//   * 写：strb[k]=1 时 mem[addr] 的第 k 个字节 <- wdata 的第 k 个字节
//   * 读：rdata <= mem[addr]，下一拍有效
//   * 读优先于写？本模块读、写各占一个 always 块，同一拍读写同一地址时
//     读拿到的是**旧值**（write-first？不是——因为读块看不到写块的新值）。
//     本设计里同一拍不会既读又写，所以不关心。
//
// ⚠ 关键约束：字节 k 与 wdata 的第 k 字节是**硬绑定**的，不是"把低字节搬到第 k 位"。
//   所以要在字内偏移处写一个字节，必须由上层先把数据移位（见 ram_win_adapter.v）。
//   这正是 wide_ram 单独用起来别扭、需要适配器的原因。
//
// 综合期程序初值
// --------------
// 定义 RAM_INIT 时，本模块会把 /tmp/main_words.hex 读进 mem（$readmemh），
// 也就是"上电即有程序"，等价于旧 virt_sram 的 $readmemh("/tmp/main.hex")。
// ⚠ 差别：宽 RAM 是**字**数组，$readmemh 要的是字级 hex，
//   所以 Makefile 先用 tools/hex2words.py 把汇编器输出的字节级 hex 转一遍。
//   不定义 RAM_INIT（或综合时）就不读文件；清不清零由 -D sim 决定：
//   仿真构建要带 -D sim，否则没写过的字读到 x。
//
// INIT 参数（内存分块之后必需）
// ----------------------------
//   新内存图有 5 块 RAM 同时被综合。程序镜像**只能进 block0**，data1-4 必须保持空。
//   所以载入与否不能再由 RAM_INIT 一个宏决定，要按实例区分：INIT=1 才 $readmemh。
//   仿真清零（-D sim）对所有块都要做，与 INIT 无关。
//=============================================================================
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
      // 仿真里给确定初值，免得读未初始化区域拿到 x。
      // 清零和 $readmemh 必须在**同一个** initial 块里按序执行：
      // 分成两个 initial 块的话，执行顺序在 Verilog 里是未定义的，
      // 清零有可能把刚读进来的程序覆盖掉。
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
