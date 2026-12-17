module rf_ram_2r1w #(
   parameter DW = 32,
   parameter AW = 4
) (
   input                clk,
   input                we,        // 写使能
   input  [AW-1:0]      waddr,     // 写地址
   input  [DW-1:0]      wdata,     // 写数据
   input  [AW-1:0]      raddr1,    // 读地址 1（与写地址无关）
   input  [AW-1:0]      raddr2,    // 读地址 2
   output reg [DW-1:0]  rdata1,    // 读数据 1（寄存器输出，晚一拍）
   output reg [DW-1:0]  rdata2     // 读数据 2（寄存器输出，晚一拍）
);

   // ⚠ 这个属性是**载荷**，不是注释。去掉它就会退回分布式 RAM。
   (* ram_style = "block" *)
   reg [DW-1:0] mem [0:(1<<AW)-1];

   // 上电清 0。综合时会被写成 BSRAM 的 INIT_RAM_xx 参数 ——
   //   0 号条目靠这个恒为 0（regf 永不写地址 0）。
   integer i;
   initial begin
      for (i = 0; i < (1<<AW); i = i + 1)
         mem[i] = {DW{1'b0}};
   end

   // 写口。单独一个 always 块 —— memory_collect 按 (时钟, 使能, 地址) 分组，
   //   分开写才是"写口"和"读口"两个独立的口。
   always @(posedge clk)
      if (we) mem[waddr] <= wdata;

   // 读口 1、读口 2。yous 会把数组复制成两份、写口广播到两份。
   always @(posedge clk)
      rdata1 <= mem[raddr1];

   always @(posedge clk)
      rdata2 <= mem[raddr2];

endmodule
