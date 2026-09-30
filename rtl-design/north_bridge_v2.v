// 北桥：只做「地址译码 + 片选 + 回读 mux」。设备一律由 soc_v2.v 例化。
//
// 为什么设备要搬出去：
//   1. 桥的职责应该只有互连。原来它同时兼着 usart/内存/中断控制器的例化，
//      连 USE_USART 的条件编译都在这里，设备一增减桥就得跟着改。
//   2. 下一步要把桥做成 M 主 N 从，从机端口必须是"从模块外部引出的端口"
//      才能参数化。
//
// 从机侧信号分两类：
//   - 公共通路 s_addr/s_wdata/s_byte_en/s_we：与主机侧直连。每个从机都接同一份，
//     地址也**原样**送出去（不做基址减法）——每块 RAM 的适配器自己按 AW 取低位，
//     因为每块都比自身大小对齐，s_addr[AW+1:2] 正好就是块内字偏移。
//   - 每个从机一根门控 valid（= req_valid && 该设备片选）：one-hot，同一拍最多
//     一根为 1。片选只在本模块内部生成，不引出端口：地址译码是桥的内部实现，
//     外面（包括 tb）不该依赖它；设备侧只看到"这一拍这笔事务是不是我的"。
//
//=============================================================================
// 内存图（与 doc/dma-design.md §3 一致）
//=============================================================================
//   0x0000_0000 - 0x0000_3FFF   block0   16K   恒 CPU（bootcode + 全局量 + 栈）
//   0x0000_4000 - 0x0000_4FFF   data1     4K
//   0x0000_5000 - 0x0000_5FFF   data2     4K
//   0x0000_6000 - 0x0000_6FFF   data3     4K
//   0x0000_7000 - 0x0000_7FFF   data4     4K
//   0x0000_8000 - 0xFFFF_7FFF   未分配（可扩展；用非 0 基址访问）
//   0xFFFF_8000 - 0xFFFF_FFFF   MMIO     32K
//     0xFFFF_E000  槽 24   周期计数器（P5，未接）
//     0xFFFF_F000  槽 28   intr_ctrl   （旧 0x0001_0000）
//     0xFFFF_F400  槽 29   usart1      （旧 0x0001_0400）
//     0xFFFF_F800  槽 30   gpio        （旧 0x0001_0800）
//     0xFFFF_FC00  槽 31   DMA + 总线控制（P1/P2，未接）
//
// 为什么低 32K RAM / 高 32K MMIO：load/store 的偏移是 16 位**符号扩展**
// （instruction_decoder.v:28-32），所以从 r0 出发能直连的恰好是
// 0x0000_0000-0x0000_7FFF 和 0xFFFF_8000-0xFFFF_FFFF。这样摆完，
// 系统里每个地址都是一条 `lw/sw rd, off(r0)` 直接够到，不需要 lui/基址寄存器。
//
// ⚠ 译码必须精确到块/槽。RAM 实例会**忽略自己用不到的高位地址**，
//   所以 blk0/dat/mmio 三者必须互斥且各自收紧，否则 0x8000 会悄悄镜像进 data1。
//   见 doc/dma-design.md §3.3。
//=============================================================================
module north_bridge_v2 #
  (
    parameter 
   data_digits = 32,
   data_bytes = 4
   )
   (
     input			     clk, rst,	// 本次未用（纯组合），留给下一步的仲裁器

    //对外接口 cpu为主机 本模块为从机
     output reg			     req_done,	     // 请求传输完成脉冲
     output reg			     req_ready,	     // 总线设备就绪
     output reg [data_digits - 1:0]  req_rdata,	     // 读数据
     input wire			     req_we,	     // 写使能，低电平为读取
     input [data_digits - 1:0]	     req_addr,	     // 请求地址
     input wire [data_digits - 1:0]  req_wdata,	     // 写数据
     input wire			     req_valid,	     // 请求有效
     input wire [data_bytes - 1:0]   req_byte_en,    // 字节使能

    //对外接口 从机侧公共通路（广播给所有从机，桥不加工）
     output wire [data_digits - 1:0] s_addr,	     // 请求地址（原样，不做基址减法）
     output wire [data_digits - 1:0] s_wdata,	     // 写数据
     output wire [data_bytes - 1:0]  s_byte_en,	     // 字节使能
     output wire		     s_we,	     // 写使能

    //从机 0：block0 0x0000_0000 - 0x0000_3FFF（16K，恒 CPU）
     output wire		     b0_valid,
     input wire			     b0_ready,
     input wire			     b0_done,
     input wire [data_digits - 1:0]  b0_rdata,

    //从机 1：data1 0x0000_4000 - 0x0000_4FFF
     output wire		     d1_valid,
     input wire			     d1_ready,
     input wire			     d1_done,
     input wire [data_digits - 1:0]  d1_rdata,

    //从机 2：data2 0x0000_5000 - 0x0000_5FFF
     output wire		     d2_valid,
     input wire			     d2_ready,
     input wire			     d2_done,
     input wire [data_digits - 1:0]  d2_rdata,

    //从机 3：data3 0x0000_6000 - 0x0000_6FFF
     output wire		     d3_valid,
     input wire			     d3_ready,
     input wire			     d3_done,
     input wire [data_digits - 1:0]  d3_rdata,

    //从机 4：data4 0x0000_7000 - 0x0000_7FFF
     output wire		     d4_valid,
     input wire			     d4_ready,
     input wire			     d4_done,
     input wire [data_digits - 1:0]  d4_rdata,

    //从机 5：中断控制器 0xFFFF_F000 - 0xFFFF_F3FF
     output wire		     ic_valid,
     input wire			     ic_ready,
     input wire			     ic_done,
     input wire [data_digits - 1:0]  ic_rdata,

    //从机 6：片上 usart1 0xFFFF_F400 - 0xFFFF_F7FF
     output wire		     uc1_valid,
     input wire			     uc1_ready,
     input wire			     uc1_done,
     input wire [data_digits - 1:0]  uc1_rdata,

    //从机 7：简单 GPIO 0xFFFF_F800 - 0xFFFF_FBFF
     output wire		     gpio_valid,
     input wire			     gpio_ready,
     input wire			     gpio_done,
     input wire [data_digits - 1:0]  gpio_rdata
   );

   //========================================================================
   // 低 32K：RAM（block0 16K + data1-4 各 4K）
   //========================================================================
   wire		    blk0_sel = (req_addr[31:14] == 18'b0);	       // 16K，0x0000-0x3FFF
   wire		    dat_sel  = (req_addr[31:15] == 17'b0) && req_addr[14]; // 0x4000-0x7FFF
   wire [1:0]	    dat_idx  = req_addr[13:12];		       // 块号：0=data1 .. 3=data4

   wire		    d1_sel = dat_sel && (dat_idx == 2'd0);
   wire		    d2_sel = dat_sel && (dat_idx == 2'd1);
   wire		    d3_sel = dat_sel && (dat_idx == 2'd2);
   wire		    d4_sel = dat_sel && (dat_idx == 2'd3);

   //========================================================================
   // 高 32K：MMIO 0xFFFF_8000 - 0xFFFF_FFFF
   //========================================================================
   wire		    mmio_sel = (req_addr[31:16] == 16'hFFFF) && req_addr[15];

   // 槽号取 addr[14:10]（5 位 = 32 槽 × 1K = 32K），**不能只用 addr[13:10]**：
   // 后者丢掉 addr[14]，会让 0xFFFF_B000 与 0xFFFF_F000 都译成 intr_ctrl
   // （0xB000 和 0xF000 的 addr[13:10] 都是 12）—— 正是 §3.3 要防的镜像。
   wire [4:0]	    mslot = req_addr[14:10];

   wire		    ic_sel   = mmio_sel && (mslot == 5'd28);   // 0xFFFF_F000  偏移 -0x1000
   wire		    uc1_sel  = mmio_sel && (mslot == 5'd29);   // 0xFFFF_F400  偏移 -0x0C00
   wire		    gpio_sel = mmio_sel && (mslot == 5'd30);   // 0xFFFF_F800  偏移 -0x0800

   //槽 24 = 0xFFFF_E000（周期计数器，P5）与槽 31 = 0xFFFF_FC00（DMA/总线控制，P1/P2）
   //本次都不接：未译码地址走 default，ready/done 给 1 防止卡死。

   //公共通路直连：桥在数据通路上不做任何加工
   assign s_addr    = req_addr;
   assign s_wdata   = req_wdata;
   assign s_byte_en = req_byte_en;
   assign s_we      = req_we;

   //片选 + valid
   assign b0_valid   = req_valid && blk0_sel;
   assign d1_valid   = req_valid && d1_sel;
   assign d2_valid   = req_valid && d2_sel;
   assign d3_valid   = req_valid && d3_sel;
   assign d4_valid   = req_valid && d4_sel;
   assign ic_valid   = req_valid && ic_sel;
   assign uc1_valid  = req_valid && uc1_sel;
   assign gpio_valid = req_valid && gpio_sel;

   //片选信号分配：八个 sel 互斥，使用并行 mux($pmux) 而非优先级链
   task nb_sel_assign;
      input [data_digits - 1:0] rd;
      input			dn, ry;
      begin
	 req_rdata = rd;
	 req_done  = dn;
	 req_ready = ry;
      end
   endtask

   wire [7:0] __sel = {gpio_sel, uc1_sel, ic_sel, d4_sel,
		       d3_sel, d2_sel, d1_sel, blk0_sel};

   always@(*)
     case (__sel)
       8'b1000_0000: nb_sel_assign(gpio_rdata, gpio_done, gpio_ready); //简单 GPIO
       8'b0100_0000: nb_sel_assign(uc1_rdata,  uc1_done,  uc1_ready);  //片上 usart1
       8'b0010_0000: nb_sel_assign(ic_rdata,   ic_done,   ic_ready);   //中断控制器
       8'b0001_0000: nb_sel_assign(d4_rdata,   d4_done,   d4_ready);   //data4
       8'b0000_1000: nb_sel_assign(d3_rdata,   d3_done,   d3_ready);   //data3
       8'b0000_0100: nb_sel_assign(d2_rdata,   d2_done,   d2_ready);   //data2
       8'b0000_0010: nb_sel_assign(d1_rdata,   d1_done,   d1_ready);   //data1
       8'b0000_0001: nb_sel_assign(b0_rdata,   b0_done,   b0_ready);   //block0
       //未译码地址（含 0x8000-0xFFFF_7FFF 空洞）：不选任何设备，
       //ready/done 都给 1 防止卡死。
       default: nb_sel_assign(0,1,1);
     endcase
     
endmodule
