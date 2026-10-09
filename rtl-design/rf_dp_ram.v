// ============================================================================
// rf_dp_ram —— 双口同步 RAM：端口 A「写 + 读」共址，端口 B 只读
//
// 这是**专门照着 Gowin BSRAM 的形状**写的一个存储原语，故意不掺任何 CPU 逻辑，
// 这样它可以被单独综合、单独看报告。参考了 devices/fifo/dualport_mem.v 的写法。
//
// 为什么长这样（三条都是 memory_libmap 匹配 `$__GOWIN_DP_` 的必要条件）：
//
//   1. 读、写都在 posedge，读数据是**寄存器输出**。brams.txt 里 DP 的口类型是
//      `srsw`（同步读写），异步读的口（lutrams.txt 的 `ar`）根本匹配不上。
//   2. 端口 A 的读地址与写地址**是同一根线**（`addr_a`）。Gowin 的 DP 一个口
//      只有一根地址线，libmap 要求读写的地址 compatible 才肯并到同一个 srsw 口。
//      调用方（regf.v）负责在外面把「CPU 读地址 / 写地址 / 调试索引」mux 好。
//   3. **必须挂 `(* ram_style = "block" *)`。** 16 深 × 32 位这种小存储，
//      memory_libmap 自动挑的是分布式 RAM（lutrams.txt，cost 4/口/4bit），
//      不强制就落 LUTRAM —— 实测过，就是 16 个 RAM16SDP4 + 64 个外置 DFF。
//      dualport_mem.v 之所以不用属性也能落 BSRAM，是因为它 2048 深，LUTRAM
//      （只有 16 深）压根匹配不上；我们只有 16 深，只能靠属性。
//
// ⚠ 同址同拍读写：读到的是**写之前**的值（Gowin WRITE_MODE=0，no_change）。
//   regf.v 依赖这一点 —— 端口 A 在 `we` 有效那一拍的读结果没人用。
// ============================================================================
module rf_dp_ram #(
   parameter DW = 32,
   parameter AW = 4
) (
   input                clk,
   input                we,        // 写使能
   input  [AW-1:0]      addr_a,    // 端口 A 地址（读 + 写共用）
   input  [DW-1:0]      wd,        // 写数据
   input  [AW-1:0]      addr_b,    // 端口 B 地址（只读）
   output reg [DW-1:0]  rda,       // 端口 A 读数据（寄存器输出，晚一拍）
   output reg [DW-1:0]  rdb        // 端口 B 读数据（寄存器输出，晚一拍）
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

   // 端口 A：写与读共用 addr_a。BSRAM 的一个口本来就只有一根地址线。
   //   ⚠ 顺序不能反：`rda` 拿的是**写之前**的 mem 内容（非阻塞，右值是旧值）。
   always @(posedge clk) begin
      if (we) mem[addr_a] <= wd;
      rda <= mem[addr_a];
   end

   // 端口 B：只读。单独一个 always 块 —— memory_collect 按 (时钟, 使能, 地址)
   //   分组，分开写才明确是两个独立的读口。
   always @(posedge clk)
      rdb <= mem[addr_b];

endmodule
