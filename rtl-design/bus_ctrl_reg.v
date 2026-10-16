//=============================================================================
// bus_ctrl_reg.v -- 总线控制寄存器：设备所有权（OWN） + 违规记录（PERR）
//
// 设计依据：doc/dma-design.md §4.2（寄存器定义）与 §5.2（模块划分）。
//
// 它只管两个寄存器，**故意做成独立小模块** —— 这样能像 intr_ctrl_tb.v 那样
// 脱离 CPU、脱离北桥单独测（真的做：test-instr/autotest/owner_tb.v 里它就是
// **设备 9**（d9，0xFFFF_FC20-0xFFFF_FC3F））。
//
// 为什么所有权寄存器要独立于北桥
// ------------------------------
//   北桥是纯组合的互连（§2.2）：没有状态机、没有仲裁器。把配置寄存器塞进去
//   会立刻破坏这个性质。分开之后北桥只多一根 `own` 输入，仍然纯组合。
//
// 设备号（位号 = 设备号，与 §5.1 的表一致，北桥的 perr_dev 也用这套）
// ---------------------------------------------------------------------------
//   0 block0      ❌ 恒 CPU（bootcode + 全局量 + 栈）
//   1 data1       ✅
//   2 data2       ✅
//   3 data3       ✅
//   4 data4       ✅
//   5 intr_ctrl   ❌ 否则 DMA 能改 ISR 向量表、凭空触发中断
//   6 usart1      ✅ 收发 / 外设直通
//   7 gpio        ✅
//   8 dma_ctrl    ❌ 否则 DMA 能改自己的 SRC/DST —— 越权不可回收
//   9 bus_ctrl_reg❌ 否则 DMA 能改所有权 —— 越权不可回收
//  10 timers     ❌ 否则 DMA 能改/停 CPU 的时基（计数、重载、关掉中断）——
//                    这是"越权不可回收"的又一种：定时器一停，靠它推进的
//                    状态机全部瘫住，而且 DMA 自己不会因此报错。
//
//   0/5/8/9/10 五个"恒 CPU"不靠掩码实现，而是**北桥那边硬连线 own=0**（§5.4 的
//   "对恒 CPU 的设备硬连线 0"）。掩码只负责"哪些位可写"，两者职责不同：
//     * 掩码 = 这个寄存器写下去的位里，哪些真的被采用；
//     * 硬连线 = 就算 own[0] 被想方设法置 1，北桥也不认。
//   双保险，且新增设备只需改 OWN_WR_MASK 一行。
//
// 寄存器（块内偏移；基址 0xFFFF_FC20）
// ---------------------------------------------------------------------------
//   +0x00  OWN  [15:0] 每设备一位（可写位见 OWN_WR_MASK）      复位 0 = 全 CPU
//   +0x04  PERR [3:0] 违规设备号  [4]由DMA违规 [5]由CPU违规
//              [6]违规的是内存设备（否则外设） [15]valid（W1C）
//
// 三条容易踩的坑（§7.3/§7.4/§7.5），本文件都按规范处理了：
//   1. **违规绝不能拉停**：北桥对违例返回 done=1/rdata=0（与未译码地址同待遇），
//      本模块只负责把这件事记下来。这个设计没有总线异常通道，一拉停就是
//      "板子突然不跑了，没有任何线索"。
//   2. **done / W1C 必须加 in_txn 保护**：主机会把 valid 多持一拍，没有这层保护
//      同一次违规会被记两次、同一次清会被清两次（gpio_reg.v:26-28 就是这个坑）。
//   3. **复位值全 0 = 全归 CPU**：安全缺省。反过来的话上电就进违规。
//
// 写 OWN 时**不要**顺手清 PERR —— 两个寄存器各管各的（§5.2）。
//=============================================================================
module bus_ctrl_reg #(
   parameter data_digits = 32
)(
   input                        clk,
   input                        rst,

   // ---- 总线从机口（CPU/DM 侧；北桥掩码后仍是完整地址，靠 addr[2] 分寄存器）----
   input                        req_valid,
   input                        req_we,
   input [data_digits-1:0]      req_addr,
   input [data_digits-1:0]      req_wdata,
   output reg [data_digits-1:0] req_rdata,
   output wire                  req_ready,   // 恒 1（单周期从机）
   output wire                  req_done,    // = req_valid（与事务绑定，不写恒 1）

   // ---- 配置输出：给北桥的设备端口 mux ----
   output reg [15:0]            own,

   // ---- 违规上报：来自北桥（组合，与被拒绝的那一拍同拍）----
   input                        perr_set,
   input [3:0]                  perr_dev,
   input                        perr_is_dma,
   input                        perr_is_cpu
);

   // 哪些 OWN 位真的可写：data1-4 的 bit1-4 + usart1 的 bit6 + gpio 的 bit7 +
   // SDRAM 数据窗口的 bit11。**配置口 bit12 故意不在掩码里** —— 与 0/5/8/9/10 一样
   // 靠"掩码 + 北桥 own_eff 硬连 0"双保险。
   // ⚠ 它**不是**"唯一需要改的地方"：北桥的 own_eff 还把恒 CPU 的五个设备
   //   （0/5/8/9/10）硬连线成 0。两者是**故意的双保险** —— 掩码管"哪些位可写"，
   //   硬连线管"就算位被置 1 也不认"。代价是新增一个可归 DMA 的设备要改两处。
   localparam [15:0] OWN_WR_MASK = 16'b0000_1000_1101_1110;   // 0x08DE（bit11 = SDRAM 数据窗口）

   // 寄存器偏移：+0x00 = OWN，+0x04 = PERR，窗口 32 字节。
   // 按 addr[4:2] **精确译码**，其余偏移视为未实现（读 0、写忽略）。
   // 只用 addr[2] 一位的话，0xFFFF_FC28 会别名到 OWN —— 写一个未实现的偏移
   // 却悄悄改掉所有权，正是 §3.3 要防的那种松译码。
   wire [2:0] reg_idx  = req_addr[4:2];
   wire       sel_own  = (reg_idx == 3'd0);	// +0x00
   wire       sel_perr = (reg_idx == 3'd1);	// +0x04
   wire       sel_reg  = sel_own || sel_perr;	// 已实现的偏移

   // ---- PERR 的粘滞字段；valid 位就代表"至少发生过一次违规" ----
   reg [3:0] p_dev;
   reg       p_dma, p_cpu, p_mem, p_valid;

   // done/err 这类 W1C 寄存器的必需保护：主机多持一拍 valid 不能让同一次
   // 事件被处理两次。in_txn 比 req_valid 晚一拍落下。
   reg       in_txn;

   assign req_ready = 1'b1;        // 单周期从机
   assign req_done  = req_valid;   // 与事务绑定；不要写成恒 1

   // 只在"已实现的偏移"上写：未实现的偏移连 W1C 都不该动
   wire wr_ok = req_valid && req_we && !in_txn && sel_reg;

   always @(posedge clk) begin
      if (rst) begin
         own     <= 16'h0;        // 复位 = 全归 CPU（§7.5）
         p_dev   <= 4'h0;
         p_dma   <= 1'b0;
         p_cpu   <= 1'b0;
         p_mem   <= 1'b0;
         p_valid <= 1'b0;
         in_txn  <= 1'b0;
      end else begin
         in_txn <= req_valid;

         // ---- 1) 软件写（放在违规记录之前：违规记录是"后到的事件"，优先级更高）----
         if (wr_ok) begin
            if (!sel_perr) begin
               // 写 OWN：只有掩码里的位被采用，掩码外的写 0 也读回 0。
               // 刻意**不**触碰 p_valid —— 两个寄存器各管各的。
               own <= req_wdata[15:0] & OWN_WR_MASK;
            end else begin
               // 写 PERR：只有 bit15 有意义，写 1 清掉整条违规记录（W1C）
               if (req_wdata[15]) begin
                  p_valid <= 1'b0;
                  p_dev   <= 4'h0;
                  p_dma   <= 1'b0;
                  p_cpu   <= 1'b0;
                  p_mem   <= 1'b0;
               end
            end
         end

         // ---- 2) 违规记录：粘滞，直到软件写 1 清 ----
         if (perr_set) begin
            p_dev   <= perr_dev;
            p_dma   <= perr_is_dma;
            p_cpu   <= perr_is_cpu;
            // 设备 0-4 是内存，5-9 是外设
            p_mem   <= (perr_dev <= 4'd4);
            p_valid <= 1'b1;
         end
      end
   end

   // ---- 回读（组合；主机在 done 那拍采样）----
   // ⚠ PERR 的拼接必须是 16 位：{valid, 8'b0, mem, cpu, dma, dev}
   //   = 1 + 8 + 1 + 1 + 1 + 4 = 16。写成 9'b0 就变成 17 位，
   //   valid 会被顶到 bit16（32 位赋值的左侧零扩展），软件按 [15] 读永远是 0。
   always @(*) begin
      if (sel_own)
        req_rdata = {16'h0, own};
      else if (sel_perr)
        req_rdata = {p_valid, 8'b0, p_mem, p_cpu, p_dma, p_dev};
      else
        req_rdata = 32'h0;		// 未实现的偏移：读 0
   end

endmodule
