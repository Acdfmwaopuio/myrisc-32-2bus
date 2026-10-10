// ============================================================================
// rf_ram_2r1w —— 寄存器堆的存储本体：2 读口 + 1 写口，读地址与写地址**互相独立**
//
// 为什么是这个形状（每条都拿真实综合结果验证过，见文件末尾的实测记录）：
//
//   1. **读写地址分开**。Gowin 的 BSRAM 里，读和写物理上共用同一批 bitline，
//      只是方向相反（写：驱动器 → bitline；读：bitline → 灵敏放大器）。
//      所以只要地址译码分开，同拍"写 i 行、读 j 行"完全不冲突，不需要复制阵列。
//      硬件原语长这样（share/yosys/gowin/cells_xtra_gw2a.v）：
//          module SDPX9B (input CLKA,CEA, CLKB,CEB, input [13:0] ADA,ADB,
//                         input [35:0] DI, output [35:0] DO);
//      —— 一个写地址 ADA、一个读地址 ADB，位宽 36。
//      （对比真双口 DPX9B：两个口都能读能写，但每口只有 18 位 —— 因为真双口
//        必须给每个口一套独立 bitline，18Kb 的列预算对半分。36÷2=18。）
//
//   2. **读、写都在 posedge，读数据是寄存器输出** —— 这正是 brams.txt 里
//      `$__GOWIN_SDP_` 的 `port sr "R"` + `port sw "W"` 要求的形状。
//
//   3. **必须挂 `(* ram_style = "block" *)`。** 16 深 × 32 位这种小存储，
//      memory_libmap 自动挑的是分布式 RAM（cost 4 vs 128），不强制就落
//      LUTRAM（实测：16 个 RAM16SDP4，每个还要占掉一整个 SLICE）。
//
//   4. 一个 SDP 块只能提供 **1 读 + 1 写**，所以 2 个读口要靠**复制**：
//      yosys 把数组复制成 2 份、写口广播到两份，每份接一个读地址。
//      实测：1 读→1 个 SDPX9B，2 读→2 个，3 读→3 个。
//      SDP 每口能到 36 位，一份副本就装得下 32 位（DP 每口只有 18 位，反而要
//      2 块拼宽度），所以两条路都是 2 块 BSRAM，但 SDP 的形状更自然。
//
// ⚠ 同址同拍读写：Verilog 的非阻塞赋值给的是**旧值**，硬件映射出来也是旧值
//   （SDP 规则里没有 WRITE_MODE 选项，取硬件默认 no_change），两者一致。
//   不过地址拆开之后，微码本来就不需要同址读写（先读后写），所以无所谓。
//
// 实测记录（/tmp/sdpexp/，`yosys synth_gowin -family gw2a`，16 深 × 32 位）：
//   2 读 1 写 + ram_style=block         -> SDPX9B ×2  (BIT_WIDTH=36/36)
//   2 读 1 写 + 端口 A 读写共址 + block -> SDPX9B ×2  ← 与上一行**完全相同**
//   2 读 1 写 + 无 ram_style            -> RAM16SDP4 ×16
//   1 读 1 写 + block                   -> SDPX9B ×1
//   3 读 1 写 + block                   -> SDPX9B ×3
//   即：**共址那个 mux 对综合结果毫无影响**，yosys 一律按 SDP 映射。它唯一的作用
//   是让硬件里读地址也跟着写地址跑，凭空造出"写完紧接着读会拿到 mem[wd]"的坑。
//
// ⚠ 上面那批实验都是 16 深。现在 regf 把 AW 传成 9（32 个上下文 × 16 个，
//   512 行）。**"512 行仍然是一块 SDPX9B"是从配置里读出来的、还没实测**：
//   `share/yosys/gowin/brams.txt` 的 `$__GOWIN_SDP_` 声明 `abits 14`、
//   `widths ... 36`，而 cells_xtra_gw2a.v 里 SDPX9B 的 INIT_RAM_00..3F 共
//   64 × 288 位 = 18432 bit = 512 × 36 —— 所以 512 行 × 32 位正好塞满一块。
//   真要用满 32 个上下文之前，值得单独跑一次 yosys 确认 SDPX9B 仍然是 2 个
//   （两个读口各复制一份），而不是因为深度变大被拆成 4 个。
// ============================================================================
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
