// 北桥：M 主 N 从的互连 —— 「两个主机口 + 十一个设备端口 + 每端口 2:1 所有权 mux」。
//
// 设计依据：doc/dma-design.md §2（为什么不需要仲裁器）、§5.4（本文件的改造）、
// §7.2（own 中途变更）、§7.3（违规绝不拉停）。
//
//=============================================================================
// 为什么没有仲裁器（本设计的核心结论，先说清楚，否则会觉得少了点什么）
//=============================================================================
//   所有权是**排他**的：任一时刻一个设备端口最多被一个主机选中（由 own 决定）。
//   每个设备又是独立的物理 RAM / 独立的从机，所以：
//     * 没有任何时刻"两个主机抢同一笔事务" → 不需要 grant/优先级/锁存那一套；
//     * 北桥里**没有状态机**，只有组合 mux。唯一的新增时序是每设备一个 owner
//       锁存位（§7.2），总计 11 个 FF。
//
//   前提是多块**真** RAM（§2.3）：block0 归 CPU、data1-4 可归 DMA，CPU 取指与
//   DMA 搬运落在不同的 BSRAM 上才互不拖慢。外设侧本来就不占 RAM 口。
//
//   对比：如果坏境退化回"一块 RAM 切几个逻辑口"，这里立刻要加 RAM 口仲裁器。
//
//=============================================================================
// 设备端口编号（位号 = own 的位号 = perr_dev 的编号，全套统一）
//=============================================================================
//   0 block0      0x0000_0000-0x0000_3FFF  16K   ❌ 恒 CPU
//   1 data1       0x0000_4000-0x0000_5FFF   8K   own[1]
//   2 data2       0x0000_6000-0x0000_7FFF   8K   own[2]
//   3 data3       0x0000_8000-0x0000_9FFF   8K   own[3]  ⚠ r0 直连区之外
//   4 data4       0x0000_A000-0x0000_BFFF   8K   own[4]  ⚠ r0 直连区之外
//   5 intr_ctrl   0xFFFF_F000                    ❌ 恒 CPU
//   6 usart1      0xFFFF_F400                    own[6]
//   7 gpio        0xFFFF_F800                    own[7]
//   8 dma_ctrl    0xFFFF_FC00                    ❌ 恒 CPU（DMA 不能改自己）
//   9 bus_ctrl_reg 0xFFFF_FC20                   ❌ 恒 CPU（DMA 不能改所有权）
//  10 timers      0xFFFF_EC00（2 通道）          ❌ 恒 CPU（DMA 不该碰时基）
//  11 SDRAM 数据窗 0x0080_0000-0x00FF_FFFF  8M  own[11]
//  12 SDRAM 配置口 0xFFFF_E800（4 寄存器）      ❌ 恒 CPU（DMA 不该改刷新周期）
//
//   内存和外设在这张表里**完全平等** —— 这就是"允许 DMA 控制外设"在硬件上的
//   全部含义：外设只是多几个可以写 1 的 own 位，走的是同一段 mux 代码。
//
//   五个"恒 CPU"（0/5/8/9/10）不靠 bus_ctrl_reg 的掩码兜底，而是这里**硬连线 own=0**
//   （见 own_eff）：掩码管"哪些位可写"，硬连线管"就算位被置 1 也不认"。
//
//=============================================================================
// 译码（两套，每个主机一份）
//=============================================================================
//   主机口 0（CPU/DM）和主机口 1（DMA）各自有一份地址，可能同拍指向**不同**设备，
//   所以译码必须做两遍，回读也必须各选各的。这是与"单主机版本"最大的结构差异。
//
//   译码必须精确到块/槽：RAM 实例会忽略自己用不到的高位地址，译码松了就会镜像。
//   MMIO 槽号取 addr[14:10]（5 位 32 槽），**不能只用 addr[13:10]** —— 后者丢掉
//   addr[14]，会让 0xFFFF_B000 与 0xFFFF_F000 都译成 intr_ctrl。
//
//=============================================================================
// 违规：返回错误事务，绝不拉停（§7.3）
//=============================================================================
//   本设计**没有总线异常/陷阱通道**（intr_ctrl 是唯一能打断 CPU 的机制），所以
//   "不给响应"等于 CPU 的 mc_wait_req_ready 永远等下去 —— 表现成"板子突然不跑了，
//   没有任何线索"。因此违规和被拒绝的访问一律返回 done=1/ready=1/rdata=0
//   （与下面 default 分支对未译码地址的处理一致，是现成的先例），同时拉
//   perr_set 让 bus_ctrl_reg 记下来、让 DMA 中止。
//
//   被违规拒绝的主机，其设备端口**不发 valid** —— 违规主机碰不到设备。
//=============================================================================
module north_bridge_v2 #
  (
    parameter
   data_digits = 32,
   data_bytes = 4
   )
   (
     input			     clk, rst,	// 只被 owner 锁存用到（其余是纯组合）

    // ===================== 主机口 0：CPU / DM =====================
     input wire			     h0_req_valid,
     input wire			     h0_req_we,
     input wire [data_digits - 1:0]  h0_req_addr,
     input wire [data_digits - 1:0]  h0_req_wdata,
     input wire [data_bytes - 1:0]   h0_req_byte_en,
     output reg			     h0_req_ready,
     output reg			     h0_req_done,
     output reg [data_digits - 1:0]  h0_req_rdata,

    // ===================== 主机口 1：DMA =====================
     input wire			     h1_req_valid,
     input wire			     h1_req_we,
     input wire [data_digits - 1:0]  h1_req_addr,
     input wire [data_digits - 1:0]  h1_req_wdata,
     input wire [data_bytes - 1:0]   h1_req_byte_en,
     output reg			     h1_req_ready,
     output reg			     h1_req_done,
     output reg [data_digits - 1:0]  h1_req_rdata,

    // ===================== 所有权 / 违规上报 =====================
     input wire [15:0]		     own,	   // 位号 = 设备号，来自 bus_ctrl_reg
     output reg			     perr_set,	   // 本拍有违例
     output reg [3:0]		     perr_dev,	   // 违规的设备号
     output reg			     perr_is_dma,  // 违规方是 DMA
     output reg			     perr_is_cpu,  // 违规方是 CPU/DM

    // ============ 主机口 0 的"这笔事务到底成不成"（给 DM 用）============
    // 为什么单独出两根线，而不是让 DM 去看 perr_set：
    //   1) perr_set **不覆盖未译码**（它只报所有权违规）。而"未译码"恰恰是 DM
    //      最需要知道的 —— 北桥对未译码地址给的是**静默的错误事务**
    //      （decide_resp 里 sel==0 与 |viol 合并成 done=1/rdata=0），
    //      主机从响应上分不清"读到 0"和"这里根本没东西"。
    //   2) perr_set 的优先级是"DMA 违规优先"。DMA 跑在自由时钟上、停机时并不停，
    //      所以它**可能**和 DM 的违规同拍发生，那一拍 perr_is_cpu 会被压掉，
    //      DM 就漏判了。这里直接取 |viol_h0，没有这个竞态。
    // 两根都是组合信号，与 h0_req_addr 同拍有效 —— DM 在整个事务期间保持地址
    // （dbg.v 的 BS_WAIT 里 req_valid 一直举着），所以它在 req_done 那拍采得到。
     output wire		     h0_nodev,	   // h0 的地址没命中任何设备 = 未分配
     output wire		     h0_viol,	   // h0 撞了归 DMA 的设备

    // ===================== 设备端口 ×12 =====================
    // 每设备一套完整通路。之所以不能再用"一根公共 s_addr 广播"：两个主机可能
    // 同拍访问**不同**设备，各有各的地址。
    //
    // d0：block0（16K）
     output wire		     d0_valid,
     output wire		     d0_we,
     output wire [data_bytes - 1:0]  d0_byte_en,
     output wire [data_digits - 1:0] d0_addr,
     output wire [data_digits - 1:0] d0_wdata,
     input wire			     d0_ready,
     input wire			     d0_done,
     input wire [data_digits - 1:0]  d0_rdata,

    // d1：data1（4K）
     output wire		     d1_valid,
     output wire		     d1_we,
     output wire [data_bytes - 1:0]  d1_byte_en,
     output wire [data_digits - 1:0] d1_addr,
     output wire [data_digits - 1:0] d1_wdata,
     input wire			     d1_ready,
     input wire			     d1_done,
     input wire [data_digits - 1:0]  d1_rdata,

    // d2：data2（4K）
     output wire		     d2_valid,
     output wire		     d2_we,
     output wire [data_bytes - 1:0]  d2_byte_en,
     output wire [data_digits - 1:0] d2_addr,
     output wire [data_digits - 1:0] d2_wdata,
     input wire			     d2_ready,
     input wire			     d2_done,
     input wire [data_digits - 1:0]  d2_rdata,

    // d3：data3（4K）
     output wire		     d3_valid,
     output wire		     d3_we,
     output wire [data_bytes - 1:0]  d3_byte_en,
     output wire [data_digits - 1:0] d3_addr,
     output wire [data_digits - 1:0] d3_wdata,
     input wire			     d3_ready,
     input wire			     d3_done,
     input wire [data_digits - 1:0]  d3_rdata,

    // d4：data4（4K）
     output wire		     d4_valid,
     output wire		     d4_we,
     output wire [data_bytes - 1:0]  d4_byte_en,
     output wire [data_digits - 1:0] d4_addr,
     output wire [data_digits - 1:0] d4_wdata,
     input wire			     d4_ready,
     input wire			     d4_done,
     input wire [data_digits - 1:0]  d4_rdata,

    // d5：中断控制器
     output wire		     d5_valid,
     output wire		     d5_we,
     output wire [data_bytes - 1:0]  d5_byte_en,
     output wire [data_digits - 1:0] d5_addr,
     output wire [data_digits - 1:0] d5_wdata,
     input wire			     d5_ready,
     input wire			     d5_done,
     input wire [data_digits - 1:0]  d5_rdata,

    // d6：片上 usart1
     output wire		     d6_valid,
     output wire		     d6_we,
     output wire [data_bytes - 1:0]  d6_byte_en,
     output wire [data_digits - 1:0] d6_addr,
     output wire [data_digits - 1:0] d6_wdata,
     input wire			     d6_ready,
     input wire			     d6_done,
     input wire [data_digits - 1:0]  d6_rdata,

    // d7：简单 GPIO
     output wire		     d7_valid,
     output wire		     d7_we,
     output wire [data_bytes - 1:0]  d7_byte_en,
     output wire [data_digits - 1:0] d7_addr,
     output wire [data_digits - 1:0] d7_wdata,
     input wire			     d7_ready,
     input wire			     d7_done,
     input wire [data_digits - 1:0]  d7_rdata,

    // d8：DMA 引擎的寄存器窗（面向 CPU 的那一侧）
     output wire		     d8_valid,
     output wire		     d8_we,
     output wire [data_bytes - 1:0]  d8_byte_en,
     output wire [data_digits - 1:0] d8_addr,
     output wire [data_digits - 1:0] d8_wdata,
     input wire			     d8_ready,
     input wire			     d8_done,
     input wire [data_digits - 1:0]  d8_rdata,

    // d9：总线控制寄存器（OWN / PERR）
     output wire		     d9_valid,
     output wire		     d9_we,
     output wire [data_bytes - 1:0]  d9_byte_en,
     output wire [data_digits - 1:0] d9_addr,
     output wire [data_digits - 1:0] d9_wdata,
     input wire			     d9_ready,
     input wire			     d9_done,
     input wire [data_digits - 1:0]  d9_rdata,

    // d10：定时器 / 计数器（devices/timers/hsbus_timer_pair.v —— **两个通道
    //      共用这一个端口**，地址 0xFFFF_EC00）
     output wire		     d10_valid,
     output wire		     d10_we,
     output wire [data_bytes - 1:0]  d10_byte_en,
     output wire [data_digits - 1:0] d10_addr,
     output wire [data_digits - 1:0] d10_wdata,
     input wire			     d10_ready,
     input wire			     d10_done,
     input wire [data_digits - 1:0]  d10_rdata,

    // d11：**SDRAM 数据窗口**（devices/sdram/sdram_dev.v 的 d_* 口）
    //      0x0080_0000-0x00FF_FFFF（8MB）。窗口按自身大小对齐 ⇒ 设备只吃
    //      addr[22:0]，北桥不必减基址（与 ram_win_adapter 同一套约定）。
    //      ⚠ 语义是"字节窗口"：非对齐读要返回"从 req_addr 起的 4 字节"，
    //        移位由设备侧做（cpu_2bus_ver.v:118-121 只按 byte_en 掩码）。
     output wire			     d11_valid,
     output wire			     d11_we,
     output wire [data_bytes - 1:0]  d11_byte_en,
     output wire [data_digits - 1:0] d11_addr,
     output wire [data_digits - 1:0] d11_wdata,
     input wire			     d11_ready,
     input wire			     d11_done,
     input wire [data_digits - 1:0]  d11_rdata,

    // d12：**SDRAM 配置/状态寄存器**（同一设备的第二个口，0xFFFF_E800）
    //      为什么不合进 d11：归属不同 —— 数据窗口要能归 DMA（own[11] 可写），
    //      配置口能动 REF_PERIOD / 强制刷新，必须恒 CPU（own[12] 硬连 0）。
    //      合并会让 own[11]=1 顺手把"改刷新周期"的权力交给 DMA，而一处杂散
    //      描述符就能静默毁掉整片刷新。既有先例：dma_ctrl 与 bus_ctrl_reg
    //      共用一个 MMIO 槽却分成两个口，理由相同（见 §5.1 的 OWN 表）。
     output wire			     d12_valid,
     output wire			     d12_we,
     output wire [data_bytes - 1:0]  d12_byte_en,
     output wire [data_digits - 1:0] d12_addr,
     output wire [data_digits - 1:0] d12_wdata,
     input wire			     d12_ready,
     input wire			     d12_done,
     input wire [data_digits - 1:0]  d12_rdata
   );

   //========================================================================
   // 设备号（只用于可读性；位号就是它）
   //========================================================================
   // 设备端口个数。
   // **只能是 localparam，不能是 parameter**：下面的端口列表（d0_* .. d10_*）
   // 是逐个写死的，Verilog-2001 没有"数组端口"，所以个数是**结构性**的、
   // 不可配置。做成 parameter 会给人"能改"的错觉 —— 改了以后循环会漏掉后面
   // 的设备，属于最坏的那种假参数。
   // 它的价值是：内部所有宽度与循环边界只有一个来源，不用满文件找那个 10。
   //
   // ⚠ 真要改这个数，必须同时改这些地方：端口列表、N_DEV（+设备号 localparam）、
   //    decode_addr 的积项、own_eff（**项数必须正好 N_DEV**）、端口↔数组的八条拼接、
   //    decide_resp 的常量分支、enc_dev，以及 **owner_tb.v**（它自己摆了 11 个端口
   //      * iverilog 报 "out of bounds array access dev_addr[10]" —— autotest 和
   //        板级 `make check` 都会拦下来；
   //      * yosys **不报**：宽度不匹配它静默截断、越界数组访问静默当 x
   //        （`$error` 也不支持，做不了 elaboration 断言）。
   //    所以改完 N_DEV 之后一定要跑一次测试或 `make check`，别直接 make bit。
   localparam N_DEV = 13;

   localparam [3:0] D_BLOCK0 = 4'd0, D_DATA1 = 4'd1, D_DATA2 = 4'd2,
                    D_DATA3  = 4'd3, D_DATA4 = 4'd4, D_INTR  = 4'd5,
                    D_USART  = 4'd6, D_GPIO  = 4'd7, D_DMA   = 4'd8,
                    D_BCTL   = 4'd9, D_TIMER = 4'd10,
                    D_SDRAM  = 4'd11,   // SDRAM 数据窗口（可归 DMA）
                    D_SDRAMC = 4'd12;   // SDRAM 配置口（恒 CPU）

   // MMIO 槽号 = addr[14:10]（5 位 32 槽正好覆盖 32K）。
   // ⚠ **不能只用 addr[13:10]**：那会丢掉 addr[14]，让 0xFFFF_B000 和
   //   0xFFFF_F000 都译成 intr_ctrl（两者 addr[13:10] 都是 12）。
   localparam [4:0] MS_INTR  = 5'd28,	// 0xFFFF_F000  偏移 -0x1000
                    MS_USART = 5'd29,	// 0xFFFF_F400  偏移 -0x0C00
                    MS_GPIO  = 5'd30,	// 0xFFFF_F800  偏移 -0x0800
                    MS_CTL   = 5'd31,	// 0xFFFF_FC00(_FC20) 偏移 -0x0400
                    MS_TIMER = 5'd27,	// 0xFFFF_EC00  偏移 -0x1400
                    MS_SDRAM = 5'd26;	// 0xFFFF_E800  偏移 -0x1800（SDRAM 配置口）

   //========================================================================
   // 地址译码：**写一次，两个主机各调一次**，而且**没有优先级链**
   //
   // 为什么是 task：它需要在 always @(*) 里复用、而且给出"选中哪个设备"这个
   // 多输出结果 —— always 本身做不到去重，task 是 Verilog 里干这件事的正规
   // 写法（会被 inline，不产生额外层次）。iverilog -g2012 / yosys
   // read_verilog / synth_gowin 三处都实测通过。
   //
   // 以前这里把同一张地址表写了两遍（h0/h1 各一段），改内存图时漏改一份就会
   // 让 h1 静默译错 —— 这是最典型的"复制粘贴造成的双份真相"。
   //
   // 设备号和槽号都用 localparam，不再写裸字面量（原来是 h0_sel[5] / 5'd28）。
   //
   // 为什么可以**并行译码**（2026-10-09，配合总线寄存器片后的关键路径优化）
   // -------------------------------------------------------------------------
   //   原来写成 `if / else if / else if`，靠优先级把三段地址空间串起来。
   //   但三段其实**由 a[31:14] 的几个取值就完全分开了**：
   //       低 16K    a[31:14] == 18'h0_0000        -> block0
   //       中 32K    a[31:14] == 18'h0_0001/0_0002 -> data1-4（再看 a[13]）
   //       高 32K    a[31:15] == 17'h1_FFFF        -> MMIO（再看 a[14:10]）
   //   三者互斥，所以"选中谁"是三个独立条件的**或**，不是一条优先级链。
   //   现在一位写一条积项（比较 + 与），深度 2 级，与地址段顺序无关。
   //
   //   ⚠ 顺带修掉一处**变量位选**：原来是
   //       MS_CTL: sel[a[5] ? D_BCTL : D_DMA] = 1'b1;
   //     它要先算下标、再把下标译回一位（约 2 级 mux 树）才落到 sel 上。
   //     现在拆成两条常量位赋值：sel[D_DMA] / sel[D_BCTL]，各自一条积项。
   //
   //   等价性：三段的判据逐位照抄原来的分支条件（a[31:14] 的 0 / 1 / 2 / 全 1），
   //   未命中三段时 11 位全是 0，与原来的 `default: sel = 0` 一致。
   //========================================================================
   reg [N_DEV-1:0] h0_sel;
   reg [N_DEV-1:0] h1_sel;

   task decode_addr;
      input  [data_digits - 1:0] a;
      output reg [N_DEV - 1:0]	 sel;
      begin
         // 低 16K：block0 @0x0000_0000
         sel[D_BLOCK0] = (a[31:14] == 18'h0_0000);

         // 中 32K：data1-4，各 8K @0x0000_4000
         //   每块 8K 对齐，所以只用 a[13] 分块内/块间（a[12:0] 交给 RAM 实例）。
         //   ⚠ 不能沿用旧的 a[13:12]（那是 4K 时代的写法）：漏掉一位就会让
         //     0x8000 镜像进 data1（RAM 实例忽略用不到的高位地址，见文件头 §3.3）。
         sel[D_DATA1]  = (a[31:14] == 18'h0_0001) && !a[13];   // 0x4000-0x5FFF
         sel[D_DATA2]  = (a[31:14] == 18'h0_0001) &&  a[13];   // 0x6000-0x7FFF
         sel[D_DATA3]  = (a[31:14] == 18'h0_0002) && !a[13];   // 0x8000-0x9FFF
         sel[D_DATA4]  = (a[31:14] == 18'h0_0002) &&  a[13];   // 0xA000-0xBFFF

         // SDRAM 数据窗口 @0x0080_0000-0x00FF_FFFF（8MB，8MB 对齐）
         //   与上面三段**天然互斥**：本段 a[31:23]==1，而低 16K/中 32K 要
         //   a[31:14]==0/1/2、MMIO 要 a[31:15]==0x1FFFF。所以 one-hot 不受影响，
         //   仍然是"一条积项"，可以继续并行译码（见上面 275-291 行的说明）。
         sel[D_SDRAM]  = (a[31:23] == 9'h001);

         // 高 32K：MMIO，槽号 a[14:10]
         sel[D_INTR]   = (a[31:15] == 17'h1_FFFF) && (a[14:10] == MS_INTR);
         sel[D_USART]  = (a[31:15] == 17'h1_FFFF) && (a[14:10] == MS_USART);
         sel[D_GPIO]   = (a[31:15] == 17'h1_FFFF) && (a[14:10] == MS_GPIO);
         sel[D_TIMER]  = (a[31:15] == 17'h1_FFFF) && (a[14:10] == MS_TIMER);
         // 0xFFFF_FC00-0xFC3F 一个槽号里塞了两个设备：a[5]=0 -> dma_ctrl
         // (0xFC00-0xFC1F)，a[5]=1 -> bus_ctrl_reg (0xFC20-0xFC3F)
         sel[D_DMA]    = (a[31:15] == 17'h1_FFFF) && (a[14:10] == MS_CTL) && !a[5];
         sel[D_BCTL]   = (a[31:15] == 17'h1_FFFF) && (a[14:10] == MS_CTL) &&  a[5];
         sel[D_SDRAMC] = (a[31:15] == 17'h1_FFFF) && (a[14:10] == MS_SDRAM);
         // 其余（含 0x0000_8000-0x007F_FFFF、0x0100_0000-0xFFFF_7FFF 空洞）
         // 不进任何积项 → 全 0
         // → 走"错误事务"分支
      end
   endtask

   always @(*) begin
      decode_addr(h0_req_addr, h0_sel);
      decode_addr(h1_req_addr, h1_sel);
   end

   //========================================================================
   // 所有权：能归 DMA 的取 own，恒 CPU 的硬连线 0
   //========================================================================
   //   位号：12 SDRAM 配置口 / 11 SDRAM 数据窗口 / 10 timers / 9 bus_ctrl /
   //         8 dma_ctrl / 7 gpio / 6 usart1 / 5 intr_ctrl / 4..1 data4..data1 / 0 block0
   //   ⚠ timers（10）与 0/5/8/9/12 一样**硬连线 0**：定时器是 CPU 的时基，
   //     让 DMA 把它拿走（或让 DMA 改 COUNT/CTRL）是能搞乱整个系统的越权；
   //     SDRAM 配置口同理（DMA 改 REF_PERIOD = 静默毁掉整片刷新）。
   //   ⚠ 拼接项数必须正好 N_DEV（13）：少写一项**不报错**，是整体错位 —— 那会把
   //     一台设备的应答交给另一台。改这行请数着写。
   //     让 DMA 把它拿走（或让 DMA 改 COUNT/CTRL）是能搞乱整个系统的越权。
   wire [N_DEV-1:0] own_eff = {1'b0, own[11], 1'b0, 1'b0, 1'b0, own[7], own[6],
                          1'b0, own[4], own[3], own[2], own[1], 1'b0};

   //------------------------------------------------------------------------
   // owner 锁存（§7.2）：端口 mux 是组合的，如果 CPU 在 DMA 有事务在飞时写
   // OWN，被切走的主机会突然拿到另一个设备的应答，事务当场撕裂。
   // 修法：每个设备端口在**事务期间**用锁存值，空闲时才跟随 own_eff。
   // 代价每设备 1 个 FF，共 11 个 —— 比"写 OWN 时忙就丢弃"好，因为静默丢弃
   // 是最坏的行为。
   //------------------------------------------------------------------------
   wire [N_DEV-1:0] dev_valid;

   reg [N_DEV-1:0] own_lat;

   always @(posedge clk) begin
      if (rst) own_lat <= {N_DEV{1'b0}};	// 复位 = 全归 CPU
      else     own_lat <= dev_valid ? own_lat : own_eff;
   end

   //========================================================================
   // 每个设备端口：按所有者选主机 + 判定违规
   //========================================================================
   // 每设备的通路按**设备号索引的数组**存，generate 循环里直接 dev_addr[gi]。
   // 不用 `dev_addr[gi*32 +: 32]` 那种手工位切片，两个理由：
   //   1. 位偏移要手算，10 行里错一行就是"某个设备的地址接错了"，而且报错
   //      不会指向那一行；
   //   2. 写死的 32 与 parameter data_digits 不一致 —— 改参数会静默错位。
   // 声明成 [data_digits-1:0] 就自动跟着参数走。
   // （unpacked 数组是 Verilog-2001 标准，iverilog -g2012 与 yosys
   //   `read_verilog`（不带 -sv）+ synth_gowin 都实测通过。）
   wire [data_digits - 1:0] dev_addr    [0:N_DEV-1];
   wire [data_digits - 1:0] dev_wdata   [0:N_DEV-1];
   wire [data_bytes - 1:0]  dev_byte_en [0:N_DEV-1];
   wire [N_DEV-1:0]		    dev_we;

   wire [N_DEV-1:0]		    viol_h0;		// h0 选中了归 DMA 的设备
   wire [N_DEV-1:0]		    viol_h1;		// h1 选中了归 CPU 的设备

   genvar gi;
   generate
      for (gi = 0; gi < N_DEV; gi = gi + 1) begin : g_dev
         // 该设备归 DMA 吗？（恒 CPU 的设备在上面已被 own_eff 钉成 0）
         wire dev_h1 = own_lat[gi];

         // 端口接谁：谁拥有就接谁。被违规拒绝的主机**不发 valid**。
         assign dev_valid[gi] = dev_h1 ? (h1_req_valid && h1_sel[gi])
                                       : (h0_req_valid && h0_sel[gi]);
         assign dev_we[gi]      = dev_h1 ? h1_req_we      : h0_req_we;
         assign dev_byte_en[gi] = dev_h1 ? h1_req_byte_en : h0_req_byte_en;
         assign dev_addr[gi]    = dev_h1 ? h1_req_addr    : h0_req_addr;
         assign dev_wdata[gi]   = dev_h1 ? h1_req_wdata   : h0_req_wdata;

         // 违规判据：设备归 DMA（dev_h1=1）却被 h0 选中 → CPU 违规；
         //           设备归 CPU（dev_h1=0）却被 h1 选中 → DMA 违规。
         assign viol_h0[gi] = dev_h1 && h0_req_valid && h0_sel[gi];
         assign viol_h1[gi] = (!dev_h1) && h1_req_valid && h1_sel[gi];
      end
   endgenerate

   //========================================================================
   // 主机口 0 的事务结果（见端口处的说明）：未分配 / 被 DMA 占用
   //   两个都取组合，和 h0_req_addr 同拍有效。
   //   h0_nodev 取 sel==0 而不是"decide_resp 给了错误事务" —— 后者把 sel==0
   //   和 |viol 合并了，那样 DM 就分不清"地址不存在"和"设备被别人占着"。
   //========================================================================
   assign h0_nodev = h0_req_valid && (h0_sel == {N_DEV{1'b0}});
   assign h0_viol  = h0_req_valid && (|viol_h0);

   //========================================================================
   // 端口 <-> 内部数组
   //
   // 每个方向**一条拼接赋值**，代替原来 10 条逐设备赋值：顺序在一行里一眼
   // 看得全，也不再有手工位偏移（`dev_addr[63:32]` 这类）。两侧都是 9→0，
   // 必须与上面的端口声明顺序一致 —— 这是全文件唯一需要小心的地方，
   // 所以集中写在这里、只写一次；改端口顺序也要改这里，只改一处。
   //========================================================================
   assign {d12_valid, d11_valid, d10_valid, d9_valid, d8_valid, d7_valid, d6_valid,
           d5_valid, d4_valid, d3_valid, d2_valid, d1_valid, d0_valid} = dev_valid;

   assign {d12_we, d11_we, d10_we, d9_we, d8_we, d7_we, d6_we,
           d5_we, d4_we, d3_we, d2_we, d1_we, d0_we} = dev_we;

   assign {d12_byte_en, d11_byte_en, d10_byte_en, d9_byte_en, d8_byte_en, d7_byte_en,
           d6_byte_en, d5_byte_en, d4_byte_en, d3_byte_en, d2_byte_en, d1_byte_en,
           d0_byte_en}
        = {dev_byte_en[12], dev_byte_en[11], dev_byte_en[10], dev_byte_en[9],
           dev_byte_en[8], dev_byte_en[7], dev_byte_en[6], dev_byte_en[5],
           dev_byte_en[4], dev_byte_en[3], dev_byte_en[2], dev_byte_en[1],
           dev_byte_en[0]};

   assign {d12_addr, d11_addr, d10_addr, d9_addr, d8_addr, d7_addr, d6_addr,
           d5_addr, d4_addr, d3_addr, d2_addr, d1_addr, d0_addr}
        = {dev_addr[12], dev_addr[11], dev_addr[10], dev_addr[9], dev_addr[8],
           dev_addr[7], dev_addr[6], dev_addr[5], dev_addr[4], dev_addr[3],
           dev_addr[2], dev_addr[1], dev_addr[0]};

   assign {d12_wdata, d11_wdata, d10_wdata, d9_wdata, d8_wdata, d7_wdata, d6_wdata,
           d5_wdata, d4_wdata, d3_wdata, d2_wdata, d1_wdata, d0_wdata}
        = {dev_wdata[12], dev_wdata[11], dev_wdata[10], dev_wdata[9], dev_wdata[8],
           dev_wdata[7], dev_wdata[6], dev_wdata[5], dev_wdata[4], dev_wdata[3],
           dev_wdata[2], dev_wdata[1], dev_wdata[0]};

   // 回读侧：同一条拼接，顺序仍是 10→0（必须与端口声明一致）。
   // rdata 是唯一还要被回读循环按下标索引的，所以留扁平向量；
   // 宽度按参数算，不写死 352。
   wire [N_DEV*data_digits-1:0] dev_rdata = {d12_rdata, d11_rdata, d10_rdata, d9_rdata, d8_rdata,
                              d7_rdata, d6_rdata, d5_rdata, d4_rdata, d3_rdata,
                              d2_rdata, d1_rdata, d0_rdata};
   wire [N_DEV-1:0]	dev_ready = {d12_ready, d11_ready, d10_ready, d9_ready, d8_ready, d7_ready,
                            d6_ready, d5_ready, d4_ready, d3_ready, d2_ready, d1_ready,
                            d0_ready};
   wire [N_DEV-1:0]	dev_done  = {d12_done,  d11_done,  d10_done,  d9_done,  d8_done,  d7_done,
                            d6_done,  d5_done,  d4_done,  d3_done,  d2_done,  d1_done,
                            d0_done};

   //========================================================================
   // 回读 / 应答：同样**写一次，两个主机各调一次**
   //
   // ⚠ 这里刻意把 task 要读的信号**全部做成参数**，而不是让 task 直接去读
   //   模块级的网线。原因（实测，踩过）：
   //     iverilog 的 `always @(*)` 会追 task 的**参数**，但**追不进 task 内部
   //     读的模块级信号**。单独改那种信号不会触发重算，输出停在旧值。
   //     症状是"设备侧的 done 已经拉高、主机侧的 done 恒 0"—— 很难查。
   //   全做成参数之后 @(*) 自动完整，不需要手维护敏感表（手维护就会漏）。
   //
   //   sel 是 one-hot（decode_addr 每个分支只置一位）。这条不变量必须**显式**告诉
   //   综合器，否则它只能按"优先级"实现。拿这个 task 的等价小模型单独实测（yosys 0.59）：
   //     `for` + `if`（等价写法）          → proc 后 69 个 $mux，串联的优先级链
   //     `(* parallel_case *) case (1'b1)` → proc 后 3 个 $pmux（并行 mux）
   //     （`(* parallel_case *)` 挂在 `if` 上**无效**，实测仍是 69 个 $mux；
   //      `(* full_case *)` 有效但语义变成"不匹配即 don't-care"，不能用。
   //      `unique case` 是 SystemVerilog，本仓库的 read_verilog 不带 -sv 用不了，
   //      而且 iverilog 明说不实现它的运行时断言 —— "Case unique qualities are ignored"。）
   //
   //   ⚠ 代价：case 项必须是**常量**，没法用 for 生成，所以 N_DEV = 11 被**写死**在下面，
   //     N_DEV 因此多了**第四处**要同步改的地方（见上面 240-245 行的提醒）。
   //   ⚠ `(* parallel_case *)` 是"这些分支互斥"的**语义承诺**，不是让工具闭嘴的开关：
   //     若 sel 真出现多位置 1，仿真按"第一个命中"、综合按"或"，两边会**静默不一致**。
   //     改 decode_addr 时务必保住 one-hot —— autotest 与 make check 都**盖不到**这一条。
   //     （这次改动的等价性是用 /tmp 下一支专门比对四种写法的 tb 验的，没有进仓库。）
   //
   //   未译码 / 违规 → 错误事务 ready=1, done=1, rdata=0（§7.3，绝不拉停）：
   //   本设计没有总线异常通道，"不给响应"等于主机永远等下去。
   //========================================================================
   // 取第 idx 个设备口的应答。抽成 task 是为了让 decide_resp 的 11 个分支
   // 各只有一行调用，而不是把同一组赋值抄 11 遍。
   // （perr 那边原来也用了这个套路，2026-10-09 改成了显式或网络 —— 见下文
   //   「为什么不再用 parallel_case」，理由正好相反：那里要的是结构可见。）
   // ⚠ 所有入参都走形参，不读任何模块级信号 —— 否则会踩 iverilog `always @(*)`
   //   追不进子程序内部读的那种坑（见上面 decide_resp 的说明）。
   task resp_at;
      input  [3:0]			     idx;
      input  [N_DEV - 1:0]		     rdy;
      input  [N_DEV - 1:0]		     don;
      input  [N_DEV * data_digits - 1:0]     dat;
      output reg			     ry;
      output reg			     dn;
      output reg [data_digits - 1:0]	     rd;
      begin
         ry = rdy[idx];
         dn = don[idx];
         rd = dat[idx*data_digits +: data_digits];
      end
   endtask

   task decide_resp;
      input  [N_DEV - 1:0]		     sel;
      input  [N_DEV - 1:0]		     viol;
      input  [N_DEV - 1:0]		     d_ready;
      input  [N_DEV - 1:0]		     d_done;
      input  [N_DEV * data_digits - 1:0]     d_rdata;
      output reg			     ry;
      output reg			     dn;
      output reg [data_digits - 1:0]	     rd;
      begin
         if ((sel == {N_DEV{1'b0}}) || (|viol)) begin
            ry = 1'b1;				// 未译码或违规：给错误事务
            dn = 1'b1;
            rd = {data_digits{1'b0}};
         end else begin
            // 11 个分支互斥（sel one-hot）→ $pmux。写成 for+if 会退化成优先级链。
            (* parallel_case *) case (1'b1)
              sel[0]:  resp_at(4'd0,  d_ready, d_done, d_rdata, ry, dn, rd);
              sel[1]:  resp_at(4'd1,  d_ready, d_done, d_rdata, ry, dn, rd);
              sel[2]:  resp_at(4'd2,  d_ready, d_done, d_rdata, ry, dn, rd);
              sel[3]:  resp_at(4'd3,  d_ready, d_done, d_rdata, ry, dn, rd);
              sel[4]:  resp_at(4'd4,  d_ready, d_done, d_rdata, ry, dn, rd);
              sel[5]:  resp_at(4'd5,  d_ready, d_done, d_rdata, ry, dn, rd);
              sel[6]:  resp_at(4'd6,  d_ready, d_done, d_rdata, ry, dn, rd);
              sel[7]:  resp_at(4'd7,  d_ready, d_done, d_rdata, ry, dn, rd);
              sel[8]:  resp_at(4'd8,  d_ready, d_done, d_rdata, ry, dn, rd);
              sel[9]:  resp_at(4'd9,  d_ready, d_done, d_rdata, ry, dn, rd);
              sel[10]: resp_at(4'd10, d_ready, d_done, d_rdata, ry, dn, rd);
              sel[11]: resp_at(4'd11, d_ready, d_done, d_rdata, ry, dn, rd);
              sel[12]: resp_at(4'd12, d_ready, d_done, d_rdata, ry, dn, rd);
              default: begin ry = 1'b0; dn = 1'b0; rd = {data_digits{1'b0}}; end
            endcase
         end
      end
   endtask

   always @(*) begin
      decide_resp(h0_sel, viol_h0, dev_ready, dev_done, dev_rdata,
                  h0_req_ready, h0_req_done, h0_req_rdata);
      decide_resp(h1_sel, viol_h1, dev_ready, dev_done, dev_rdata,
                  h1_req_ready, h1_req_done, h1_req_rdata);
   end

   //========================================================================
   // 违规上报（给 bus_ctrl_reg 记录、给 dma_ctrl 中止）
   //   DMA 违规优先：它必须立刻中止，比"CPU 撞了 DMA 的设备"更紧急。
   //   同一设备不可能两个主机同时违规（设备要么归 CPU 要么归 DMA），
   //   但不同设备可能同拍各违一次，所以这里要定优先级。
   //
   //   ⚠ 两个层次别混了：
   //     * 同一根 viol 向量内部**至多一位**（viol_h*[gi] 都带 h*_sel[gi]，而 sel 是
   //       one-hot）→ 可以直接并行编码，没有先后关系；
   //     * h1 与 h0 **之间**是真的优先级（两个向量可以同拍各违一次）→ 那个
   //       2:1 的先后必须留着，不能一起摊平。
   //
   // 为什么不再用 `(* parallel_case *) case (1'b1)`（2026-10-09）
   // -------------------------------------------------------------------------
   //   原来的写法是 11 个互斥分支 + 每条调用一次 task，靠 `parallel_case`
   //   属性告诉综合器"可以并成 $pmux 而不是优先级链"。
   //   问题有两个：一是**依赖工具采纳那条属性**；二是它对不上游的结构分析器
   //   （scripts/rtl_path_depth.py）和 iverilog 完全不可见
   //   因此把 11 个分支当成 7 级 OR 级联，把这条路径的深度**高估了约 4 级**，
   //   在"最长组合路径"榜单上排到了 #6/#10，误导了优化方向。
   //   现在直接写成显式的或网络：每一位是若干积项的或，深度 = ⌈log4(项数)⌉，
   //   语义与原来逐位一致，而且**工具和人都能一眼看出它没有优先级**。
   //========================================================================

   // 11 路 one-hot -> 4 位设备号。每根输出位是若干项的**或**，四根彼此独立。
   // 位号与本地设备号一致（0..10），三项以上的或按 LUT4 折成 2 级。
   function [3:0] enc_dev;
      input [N_DEV - 1:0] v;
      begin
         enc_dev[0] = v[1]  | v[3]  | v[5]  | v[7]  | v[9]  | v[11];
         enc_dev[1] = v[2]  | v[3]  | v[6]  | v[7]  | v[10] | v[11];
         enc_dev[2] = v[4]  | v[5]  | v[6]  | v[7]  | v[12];
         enc_dev[3] = v[8]  | v[9]  | v[10] | v[11] | v[12];
      end
   endfunction

   wire       any_h1 = |viol_h1;
   wire       any_h0 = |viol_h0;
   wire [3:0] dev_h1 = enc_dev(viol_h1);
   wire [3:0] dev_h0 = enc_dev(viol_h0);

   always @(*) begin
      perr_set    = any_h1 | any_h0;
      perr_is_dma = any_h1;
      // ⚠ 这一层优先级必须留着：h0 与 h1 可以同拍各违一次，DMA 优先。
      //   它现在是**一层 2:1**，不是原来的 7 级 OR 链。
      perr_is_cpu = any_h0 & ~any_h1;
      // 同上的 2:1：h1 有违规就报 h1 的设备号，否则报 h0 的。
      // 两个都没有时 any_h1=0 → 取 dev_h0=0，与原来的初值 4'h0 一致。
      perr_dev    = any_h1 ? dev_h1 : dev_h0;
   end

endmodule
