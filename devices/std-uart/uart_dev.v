//=============================================================================
// uart_dev.v -- SoC 的串口设备：总线从机 + std-uart 收发 + 大 FIFO
//
// 它是 `legacy/usart/usart-controller.v`（旧片上 usart）的替换品：
//   * 串口本体换成 `devices/std-uart/uart_{rx,tx}_std_impl.v`
//     —— 与硬件调试模块（DM）**共用同一份实现**，少一套串口逻辑；
//   * RX FIFO 换成 `devices/fifo/`（2048 字节存储、2047 可用），
//     一块 18Kb BSRAM 就装得下 —— 旧的 fifo_32B 只有 32 字节；
//   * TX 也加了一块同样的 `fifo_ctrl`（2047 可用）：写 DATA 先入队，发送器
//     自己按帧取，CPU 不用逐字节等 `tx_ready`；写满时仍丢弃（与 RX 同一策略）。
//     `tx_ready` 因此从 `~tx_busy` 变成 `~tx_fifo_full`（语义仍是"可以写 DATA"）；
//   * 保留 `rx_req` / `tx_ready`：中断聚合与 DMA 流控（doc/dma-design.md §7.9）
//     都指着它们；另外输出 `tx_empty`（TX FIFO 空 **且** 发送器空闲），
//     给"发送完成"事件用（STAT[5] 同源）。2026-11 起中断不再是 SoC 里做的
//     上升沿脉冲，而是本模块的 irq_tx/irq_rx 两根本地电平线（水位可配）。
//
//=============================================================================
// 为什么波特率做成**寄存器**而不是 parameter
//=============================================================================
//   综合之后的实际时钟可能变（13.5MHz / 27MHz / nextpnr 报的 fmax……），
//   把分频写死在 parameter 里，换个时钟就得重编比特流。做成 DIV 寄存器之后，
//   软件按实际时钟写一个数就行 —— 上板那一刻也能改。
//
//   `位周期 = DIV + 1 个 clk`（与 std-uart 的 RELOAD 语义一致，也与 dbg.v 的
//   RELOAD 一致，所以那些常数可以直接搬过来）。
//     13.5MHz / 115200  ->  13.5e6/115200 - 1 ≈ 116
//     27MHz   / 115200  ->  27e6/115200   - 1 ≈ 233
//
//   ⚠ 复位值是 116（= 默认 13.5MHz 下的 115200）。**换时钟必须让软件重写它**，
//     否则波特率就是错的 —— 这类错误在板上表现为"全是乱码"，很难查。
//   ⚠ 请在**空闲时**改 DIV：收发进行到一半改，会让当前这一帧的位宽不一致。
//
//   ⚠ **DIV 不能当"任意分频"用，收方向需要 DIV 足够大**：
//     uart_rx_std_impl 的 rx 输入有两级同步触发器（抗亚稳态必需的），
//     光是这个同步就带来 1 个 clk 的相位偏差。采样点要落在位中央，就得
//     1 个 clk << 半个位周期，也就是 **DIV+1 >> 2**。
//     实测 DIV=0（位周期 1 拍）时 RX 只有约一半的帧能收对 —— 半位周期只有
//     0.5 拍，采样点正好压在跳变沿上。DIV=1 勉强能环回。
//     正经链路请用 DIV>=116（115200）或 233（27MHz/115200）。
//     DIV=0 只对"TX 侧"和 baud_clk 有意义（一个时钟一位的玩具模型）。
//
//=============================================================================
// 寄存器（32 位，用 addr[4:2] 译码；基址 0xFFFF_F400 = 偏移 -0x0C00）
//=============================================================================
//   +0x00  DATA   [7:0]  写 = 写入 TX FIFO（要求 tx_ready；满时丢弃）
//                        读 = 从 RX FIFO 取一个字节（空则读回 0）
//   +0x04  DIV    [15:0] 波特分频，位周期 = DIV+1 个 clk          复位 116
//   +0x08  STAT   [0]tx_ready(TX FIFO 未满) [1]rx_req(有数据可读) [2]tx_busy
//                 [3]rx_full [4]rx_empty [5]tx_empty(全发完)
//                 [6]tx_wmk(irq_tx 条件成立) [7]rx_wmk(irq_rx 条件成立) 只读
//   +0x0C  TXREM  [10:0] TX FIFO **剩余可写字节数**（2047=空，0=满） 只读
//   +0x10  RXREM  [10:0] RX FIFO **剩余可接收字节数**（2047=空，0=满） 只读
//   +0x14  FICAP  [10:0] FIFO 可用容量常量 = 2047                    只读
//   +0x18  TXWMK  [10:0] TX 中断水位：**剩余可写 >= TXWMK** 时 irq_tx=1
//                        复位 2047（= 排空才中断，8051 TI 语义）
//   +0x1C  RXWMK  [10:0] RX 中断水位：**已收字节 >= RXWMK** 时 irq_rx=1
//                        复位 2047（= 收满才中断）
//
//   ⚠ 两个水位是"字节数"，不是百分比：TXWMK 越大表示越晚中断（2047=完全排空，
//     1535=队列里剩 ≤512 个时就中断）；RXWMK 越大表示越晚中断（2047=收满，
//     1=收到第一个字节就中断，即 8051 RI 的行为）。
//
//   TXREM/RXREM 就是 fifo_ctrl 的 buf_remain（见 devices/fifo/fifo_ctrl.v 的
//   "指针语义"）：**空时最大、满时为 0**，不是"已经用了多少"。
//   ⚠ 2047 而不是 2048：满判据浪费 1 格，真实可用量就是 2047，FICAP 也报这个
//     值 —— 软件用 `FICAP - TXREM` 正好得到"已排队字节数"，不会差一。
//   ⚠ 这三个都是只读；写它们落进 default 分支（读回 0、什么都不写）。
//
// ⚠ 与旧 usart 的寄存器布局**不兼容**：旧的是 "+0=data，+1=cfg(clk_sw)"、
//   8 位宽；现在改成 32 位寄存器、DIV 在 +4、状态在 +8。软件侧（含
//   legacy/usart/*.c 与 virt-usart-term 的模型）要跟着改。
//
//=============================================================================
// 时序
//=============================================================================
//   * 写 DATA / 写 DIV / 读 DIV / 读 STAT：单周期完成（ready 恒在 IDLE 拉高，
//     done 与 valid 绑定）。写 DATA 只是把字节塞进 TX FIFO，不会等串口发完。
//   * 读 DATA：两拍。头一拍就把 FIFO 的 dout 收进 rdata_lat，同时记下"要弹一个"，
//     下一拍 FIFO 才真的弹 —— 所以"一次读 = 恰好弹出一个字节"。
//     ⚠ 顺序不能反：不能在弹出之后再读 dout（原因见下面 S_IDLE 里的注释）。
//   * `req_done` 是**电平**，一直保持到 valid 撤下（与 ram_win_adapter.v 的
//     约定一致；撤早了从机会以为还有下一笔）。
//=============================================================================
module uart_dev
  (
   input	     clk,
   input	     rst,

   // ---- 总线从机口（北桥的设备端口）----
   input	     req_valid,
   input	     req_we,
   input [31:0]	     req_addr,
   input [31:0]	     req_wdata,
   output wire [31:0] req_rdata,
   output wire	     req_ready,
   output wire	     req_done,

   // ---- 串口 ----
   output	     tx,
   input	     rx,

   // ---- 给中断 / DMA 流控用的两态 ----
   output wire	     rx_req,		// RX FIFO 非空 = 可以读
   output wire	     tx_ready,		// TX FIFO 未满 = 可以写

   // ---- 发送完成（电平）：TX FIFO 空 且 发送器不在发 ----
   //   注意它和 tx_ready 不是一回事：tx_ready 在发送过程中也是 1（FIFO 有空间），
   //   tx_empty 要等最后一个字节的停止位发完才变 1。
   output wire	     tx_empty,

   // ---- 中断（两根**独立**电平线，各自可配缓冲区水位；见 +0x18 / +0x1C）----
   //   默认复位值 = "排空 / 收满"（8051 的 TI / RI 语义），也能改成任意水位：
   //     irq_tx = (FIFO 剩余可写 >= TXWMK) && !tx_busy   —— 复位 2047 => 排空
   //     irq_rx = (FIFO 已收字节  >= RXWMK)              —— 复位 2047 => 收满
   //   ⚠ 都是**电平**：ISR 必须让条件消失（写数据/读走数据/关 isr_en），
   //     否则挂起位清了还会立刻重新挂起。想要"一次完成事件"就把 intr_ctrl
   //     这一源配成上跳沿触发（intr_ctrl 每源都有 trig_type 位）。
   output wire	     irq_rx,
   output wire	     irq_tx,

   // ---- 位时钟输出（周期 = 位周期）----
   //   给"一个时钟一位"那种串口模型当位时钟用，比如
   //   devices/virt-usart-term/virt_term_rx.v。DIV=0 时就是 ~clk
   //   （⚠ 只有收方向要求 DIV 够大，见文件头；DIV=0 发是没问题的）。
   output wire	     baud_clk
   );

   //========================================================================
   // 寄存器选择
   //========================================================================
   localparam [2:0] R_DATA  = 3'd0,
		    R_DIV   = 3'd1,
		    R_STAT  = 3'd2,
		    R_TXREM = 3'd3,	// TX FIFO 剩余可写字节数
		    R_RXREM = 3'd4,	// RX FIFO 剩余可接收字节数
		    R_FICAP = 3'd5,	// FIFO 可用容量常量
		    R_TXWMK = 3'd6,	// TX 中断水位
		    R_RXWMK = 3'd7;	// RX 中断水位

   // FIFO 可用容量：11 位指针 + 2048 深存储 ⇒ 2047（满判据浪费 1 格）。
   //   只在这一处定义，R_FICAP 与软件侧的 UART_FIFO_CAP 都指向它。
   localparam [10:0] FIFO_CAP = 11'd2047;

   wire [2:0] ridx = req_addr[4:2];

   // 一次总线事务做什么，由 {req_we, ridx} 唯一决定 —— S_IDLE 里直接 case 译码，
   // 不再用 sel_* / rd_data / wr_data 那串 if-else。

   //========================================================================
   // DIV / 取数据脉冲 / TX 推送脉冲
   //========================================================================
   // 复位值 116 = 13.5MHz 下 115200（与 dbg.v 的默认 RELOAD 同源）
   reg [15:0] div = 16'd116;

   reg        rx_fifo_rd;		// 向 RX FIFO 发一次弹出请求
   reg        tx_fifo_wr;	// 向 TX FIFO 推一个字节（一拍脉冲）
   reg [7:0]  tx_fifo_wdata;	// 与 tx_fifo_wr 同拍有效

   // ---- 子模块之间的内部信号（**提前声明**：Verilog 的过程块要求先用后声明
   //      会报 "Unable to bind"；模块级 wire 虽然顺序无关，但为一致起见全放这里）----
   wire       tx_busy, tx_done;
   wire [7:0] rx_data;
   wire       rx_valid;
   wire [7:0] rx_fifo_rdata;
   wire       rx_fifo_full, rx_fifo_empty;
   wire [10:0] rx_fifo_remain;		// RX FIFO 剩余可接收字节数（2047..0）

   // ---- TX FIFO（第二块 fifo_ctrl；写侧/读侧都在下面的 TX 段里）----
   wire [7:0] tx_fifo_rdata;
   wire       tx_fifo_full, tx_fifo_empty;
   wire [10:0] tx_fifo_remain;		// TX FIFO 剩余可写字节数（2047..0）
   wire       tx_fifo_rd;
   wire       tx_start;
   reg        tx_rdy;			// dout 已跟上队首（见 TX 段的注释）

   // ---- 中断水位（+0x18 / +0x1C）：复位值 = 排空 / 收满 ----
   //   ⚠ 语义是"字节数"，不是百分比；见文件头寄存器表。
   reg [10:0] tx_wmk = 11'd2047;	// 复位值 = FIFO_CAP（下面 always 里也写一遍）
   reg [10:0] rx_wmk = 11'd2047;

   // 两条中断都是**电平**，各自独立一根线（不用 `|` 合并 —— 中断号 4/5 分开）。
   //   tx_wmk_hit：剩余可写 >= 阈值 且 发送器空闲（排空语义要求 !tx_busy）
   //   rx_wmk_hit：已收字节 >= 阈值（= FIFO_CAP - 剩余可写）
   wire tx_wmk_hit = (tx_fifo_remain >= tx_wmk) && !tx_busy;
   wire rx_wmk_hit = ((FIFO_CAP - rx_fifo_remain) >= rx_wmk);
   assign irq_rx = rx_wmk_hit;
   assign irq_tx = tx_wmk_hit;

   //========================================================================
   // 状态机：S_IDLE -> S_DONE（读 DATA 也是两拍：本拍收 dout + 发弹出请求）
   //========================================================================
   localparam [1:0] S_IDLE = 2'd0,
		    S_DONE = 2'd2;

   reg [1:0]  st;
   reg [31:0] rdata_lat;

   assign req_ready = (st == S_IDLE);
   assign req_done  = (st == S_DONE);

   always @(posedge clk) begin
      if (rst) begin
	 st           <= S_IDLE;
	 rdata_lat    <= 32'h0;
	 div          <= 16'd116;
	 rx_fifo_rd   <= 1'b0;
	 tx_fifo_wr   <= 1'b0;
	 tx_fifo_wdata <= 8'h0;
	 tx_wmk       <= FIFO_CAP;
	 rx_wmk       <= FIFO_CAP;
      end else begin
	 rx_fifo_rd <= 1'b0;			// 默认都是脉冲
	 tx_fifo_wr <= 1'b0;

	 case (st)
	   S_IDLE: begin
	      if (req_valid) begin
		 // 一次事务 = {req_we, ridx}；所有寄存器的读写都在这里分派
		 case ({req_we, ridx})
		   {1'b0, R_DATA}: begin
		      // ⚠ **先收 dout，再发弹出请求**。
		      //
		      //   dualport_mem 的读地址就是 fifo_ctrl 的 queue_head，两者在同一个
		      //   posedge 上更新。**先弹出、下一拍再读 dout** 时，dout 已经在那个
		      //   posedge 被刷成了 mem[新 head]（那格通常没写过），于是读出 0。
		      //
		      //   实测踩过：单字节环回读出来是 0，但 rx_fifo_rdata 明明是 0xA5 ——
		      //   正是这个竞态。
		      //
		      //   在这一拍收就没问题：此时的 dout 一定还是 mem[旧 head]。
		      if (rx_req) begin
			 rdata_lat  <= {24'h0, rx_fifo_rdata};
			 rx_fifo_rd <= 1'b1;	// 下一拍 FIFO 弹一个（恰好一个）
		      end else begin
			 rdata_lat <= 32'h0;	// 空读回 0，不弹
		      end
		   end

		   {1'b1, R_DATA}: begin
		      // 写 DATA：塞进 TX FIFO（满时丢弃，与 RX 同一策略）。
		      // ⚠ 写使能必须**恰好一拍**：req_valid 在 S_DONE 里可能还举着（done
		      //   是电平），所以在这里（S_IDLE，真正接受请求的那一拍）锁存数据、
		      //   发一拍推送脉冲；下一拍 FIFO 收下，不会因 valid 多持而写多次。
		      if (!tx_fifo_full) begin
			 tx_fifo_wr    <= 1'b1;
			 tx_fifo_wdata <= req_wdata[7:0];
		      end
		   end

		   {1'b1, R_DIV}:  div       <= req_wdata[15:0];
		   {1'b0, R_DIV}:  rdata_lat <= {16'h0, div};
		   {1'b0, R_STAT}: rdata_lat <= {24'h0, rx_wmk_hit, tx_wmk_hit,
						 tx_empty,
						 rx_fifo_empty, rx_fifo_full,
						 tx_busy, rx_req, tx_ready};
		   // ---- 只读：FIFO 剩余容量 / 容量常量 ----
		   //   三个都取组合值直接锁进 rdata_lat（单周期完成，与 STAT 同一拍）。
		   //   语义见文件头：**空 = 2047、满 = 0**，是"还能再装几个"而不是
		   //   "已经用了多少"；`FIFO_CAP - TXREM` 才是已排队字节数。
		   {1'b0, R_TXREM}: rdata_lat <= {21'h0, tx_fifo_remain};
		   {1'b0, R_RXREM}: rdata_lat <= {21'h0, rx_fifo_remain};
		   {1'b0, R_FICAP}: rdata_lat <= {21'h0, FIFO_CAP};
		   // ---- 中断水位：可读可写（写 = 改中断触发点）----
		   //   写只保留低 11 位；超过容量没有意义（条件永远不成立是软件的事）。
		   {1'b1, R_TXWMK}: tx_wmk <= req_wdata[10:0];
		   {1'b0, R_TXWMK}: rdata_lat <= {21'h0, tx_wmk};
		   {1'b1, R_RXWMK}: rx_wmk <= req_wdata[10:0];
		   {1'b0, R_RXWMK}: rdata_lat <= {21'h0, rx_wmk};
		   default:        rdata_lat <= 32'h0;	// 写只读寄存器 / 未实现偏移：读回 0
		 endcase
		 st <= S_DONE;
	      end
	   end

	   S_DONE:
	     if (!req_valid) st <= S_IDLE;	// 等主机撤 valid（done 是电平）

	   default: st <= S_IDLE;
	 endcase
      end
   end

   assign req_rdata = rdata_lat;

   //========================================================================
   // 串口本体：与 DM 共用同一份 std-uart 实现
   //========================================================================

   // ---- TX 侧：发送器自己从 FIFO 取字节（写侧在 S_IDLE 的 case 里）----
   //
   // ⚠ fifo_ctrl 的读口 dout 是**寄存输出**：dout 比 queue_head 晚一拍；刚写进
   //   空 FIFO 的第一个字节，要两拍后 dout 才等于它。若直接
   //   `tx_start = !empty && !busy`，第一个字节会把存储器里的旧内容发出去。
   //   所以先等 tx_rdy（dout 已跟上队首）再起帧。多等的这 1 个 clk 相对一帧
   //   的 ~10 个位周期可以忽略。弹出后 dout 同样会滞后一拍，所以 tx_rdy 清掉
   //   重等 —— 那时 tx_busy 本来就还压着，不会重复启动。
   assign tx_start   = tx_rdy && !tx_busy;
   assign tx_fifo_rd = tx_start;		// 起一帧 = 恰好弹出一个字节

   always @(posedge clk) begin
      if (rst)
	tx_rdy <= 1'b0;
      else if (tx_start)
	tx_rdy <= 1'b0;
      else if (!tx_fifo_empty)
	tx_rdy <= 1'b1;
   end

   // 有空间就能写：不再是"等这一帧发完"
   assign tx_ready = ~tx_fifo_full;

   // 发送完成 = FIFO 空 **且** 发送器空闲。
   // ⚠ 只用 tx_busy 判断"发完"是错的：FIFO 里还有排队字节时，tx_busy 在
   //   两帧之间会有一拍为 0。必须把"FIFO 空"一起算进来，否则会提前报完成。
   assign tx_empty = tx_fifo_empty && !tx_busy;

   uart_tx_std_impl utx
     (
      .clk(clk), .rst(rst),
      .reload(div),
      .start(tx_start), .data(tx_fifo_rdata),
      .tx(tx), .busy(tx_busy), .done(tx_done)
      );

   uart_rx_std_impl urx
     (
      .clk(clk), .rst(rst), .rx(rx),
      .reload(div),
      .data(rx_data), .valid(rx_valid)
      );

   //========================================================================
   // RX FIFO：devices/fifo/（2048 字节存储、2047 可用，一块 18Kb BSRAM）
   //========================================================================
   wire	      rx_fifo_wr = rx_valid && !rx_fifo_full;	// 满时丢（上层靠 rx_req 及时读）

   fifo_ctrl rxf
     (
      .clk(clk), .rst(rst),
      .wdata(rx_data),
      .rdata(rx_fifo_rdata),
      .req_wr(rx_fifo_wr),
      .req_rd(rx_fifo_rd),
      .is_full(rx_fifo_full),
      .is_empty(rx_fifo_empty),
      .buf_remain(rx_fifo_remain)	// 剩余可接收字节数（+0x10 RXREM）
      );

   assign rx_req = ~rx_fifo_empty;

   //========================================================================
   // TX FIFO：与 RX 共用同一份 devices/fifo/ 实现（2048 深、2047 可用）
   //========================================================================
   fifo_ctrl txf
     (
      .clk(clk), .rst(rst),
      .wdata(tx_fifo_wdata),
      .rdata(tx_fifo_rdata),
      .req_wr(tx_fifo_wr),
      .req_rd(tx_fifo_rd),
      .is_full(tx_fifo_full),
      .is_empty(tx_fifo_empty),
      .buf_remain(tx_fifo_remain)	// 剩余可写字节数（+0x0C TXREM）
      );

   //========================================================================
   // 位时钟输出：周期 = 位周期 = DIV+1 个 clk
   //   DIV=0 特殊处理成 ~clk（周期 1 拍）—— 那正是"一个时钟一位"的老行为，
   //   virt_term 之类的模型在玩具速率下还能直接用。
   //========================================================================
   wire [15:0] half = (div + 16'd1) >> 1;	// 半周期（DIV>=1 时 >=1）
   reg [15:0]  bcnt;
   reg	       bclk;

   always @(posedge clk) begin
      if (rst) begin
	 bcnt <= 16'd0;
	 bclk <= 1'b0;
      end else if (bcnt == 16'd0) begin
	 bcnt <= half - 16'd1;
	 bclk <= ~bclk;
      end else
	 bcnt <= bcnt - 16'd1;
   end

   assign baud_clk = (div == 16'd0) ? ~clk : bclk;

endmodule
