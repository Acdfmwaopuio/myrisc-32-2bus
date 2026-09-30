//=============================================================================
// uart_dev.v -- SoC 的串口设备：总线从机 + std-uart 收发 + 大 FIFO
//
// 它是 `devices/usart/usart_ctrl.v`（旧片上 usart）的替换品：
//   * 串口本体换成 `devices/std-uart/uart_{rx,tx}_std_impl.v`
//     —— 与硬件调试模块（DM）**共用同一份实现**，少一套串口逻辑；
//   * RX FIFO 换成 `devices/fifo/`（2048 字节存储、2047 可用），
//     一块 18Kb BSRAM 就装得下 —— 旧的 fifo_32B 只有 32 字节；
//   * 保留 `rx_req` / `tx_ready`：中断聚合与 DMA 流控（doc/dma-design.md §7.9）
//     都指着它们。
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
//   +0x00  DATA   [7:0]  写 = 发一个字节（要求 tx_ready）
//                        读 = 从 RX FIFO 取一个字节（空则读回 0）
//   +0x04  DIV    [15:0] 波特分频，位周期 = DIV+1 个 clk          复位 116
//   +0x08  STAT   [0]tx_ready(可写) [1]rx_req(有数据可读) [2]tx_busy
//                 [3]rx_full [4]rx_empty                        只读
//   +0x0C  保留（读回 0）
//
// ⚠ 与旧 usart 的寄存器布局**不兼容**：旧的是 "+0=data，+1=cfg(clk_sw)"、
//   8 位宽；现在改成 32 位寄存器、DIV 在 +4、状态在 +8。软件侧（含
//   devices/usart/*.c 与 virt-usart-term 的模型）要跟着改。
//
//=============================================================================
// 时序
//=============================================================================
//   * 写 DATA / 写 DIV / 读 DIV / 读 STAT：单周期完成（ready 恒在 IDLE 拉高，
//     done 与 valid 绑定）。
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
   output wire	     tx_ready,		// TX 空闲 = 可以写

   // ---- 位时钟输出（周期 = 位周期）----
   //   给"一个时钟一位"那种串口模型当位时钟用，比如
   //   devices/virt-usart-term/virt_term_rx.v。DIV=0 时就是 ~clk
   //   （⚠ 只有收方向要求 DIV 够大，见文件头；DIV=0 发是没问题的）。
   output wire	     baud_clk
   );

   //========================================================================
   // 寄存器选择
   //========================================================================
   localparam [2:0] R_DATA = 3'd0,
		    R_DIV  = 3'd1,
		    R_STAT = 3'd2;

   wire [2:0] ridx = req_addr[4:2];

   wire sel_data = (ridx == R_DATA);
   wire sel_div  = (ridx == R_DIV);
   wire sel_stat = (ridx == R_STAT);

   //========================================================================
   // DIV / 取数据脉冲 / TX 启动
   //========================================================================
   // 复位值 116 = 13.5MHz 下 115200（与 dbg.v 的默认 RELOAD 同源）
   reg [15:0] div = 16'd116;

   reg        fifo_rd;		// 向 FIFO 发一次弹出请求

   wire       rd_data = req_valid && !req_we && sel_data;
   wire       wr_data = req_valid && req_we  && sel_data;

   // ---- 子模块之间的内部信号（**提前声明**：Verilog 的过程块要求先用后声明
   //      会报 "Unable to bind"；模块级 wire 虽然顺序无关，但为一致起见全放这里）----
   wire       tx_busy, tx_done;
   wire [7:0] rx_data;
   wire       rx_valid;
   wire [7:0] fifo_rdata;
   wire       fifo_full, fifo_empty;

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
	 st          <= S_IDLE;
	 rdata_lat   <= 32'h0;
	 div         <= 16'd116;
	 fifo_rd     <= 1'b0;
      end else begin
	 fifo_rd <= 1'b0;			// 默认是脉冲

	 // ---- DIV 是普通寄存器，随时可写（软件负责只在空闲时改）----
	 if (req_valid && req_we && sel_div)
	   div <= req_wdata[15:0];

	 case (st)
	   S_IDLE: begin
	      if (req_valid) begin
		 if (rd_data && rx_req) begin
		    // ⚠ **先收 dout，再发弹出请求**。
		    //
		    //   dualport_mem 的读地址就是 fifo_ctrl 的 queue_head，两者在同一个
		    //   posedge 上更新。**先弹出、下一拍再读 dout** 时，dout 已经在那个
		    //   posedge 被刷成了 mem[新 head]（那格通常没写过），于是读出 0。
		    //
		    //   实测踩过：单字节环回读出来是 0，但 fifo_rdata 明明是 0xA5 ——
		    //   正是这个竞态。
		    //
		    //   在这一拍收就没问题：此时的 dout 一定还是 mem[旧 head]。
		    rdata_lat <= {24'h0, fifo_rdata};
		    fifo_rd   <= 1'b1;		// 下一拍 FIFO 弹一个（恰好一个）
		    st        <= S_DONE;
		 end else if (rd_data) begin
		    rdata_lat <= 32'h0;		// 空读回 0，不弹
		    st        <= S_DONE;
		 end else begin
		    // 写 DATA（发字节）/ 写 DIV / 读 DIV / 读 STAT：本拍就有结果
		    if (sel_data && !req_we)      rdata_lat <= 32'h0;
		    else if (sel_div  && !req_we) rdata_lat <= {16'h0, div};
		    else if (sel_stat && !req_we) rdata_lat <= {27'h0, fifo_empty,
								fifo_full, tx_busy,
								rx_req, tx_ready};
		    else                          rdata_lat <= 32'h0; // 保留偏移
		    st <= S_DONE;
		 end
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

   // 写 DATA 且 TX 空闲 -> 起一帧。tx_ready 就是 !tx_busy，所以这里等价于
   // "只要主机按握手来写，就不会丢字节"。
   wire tx_start = wr_data && tx_ready;

   uart_tx_std_impl utx
     (
      .clk(clk), .rst(rst),
      .reload(div),
      .start(tx_start), .data(req_wdata[7:0]),
      .tx(tx), .busy(tx_busy), .done(tx_done)
      );

   uart_rx_std_impl urx
     (
      .clk(clk), .rst(rst), .rx(rx),
      .reload(div),
      .data(rx_data), .valid(rx_valid)
      );

   assign tx_ready = ~tx_busy;

   //========================================================================
   // RX FIFO：devices/fifo/（2048 字节存储、2047 可用，一块 18Kb BSRAM）
   //========================================================================
   wire	      fifo_wr = rx_valid && !fifo_full;	// 满时丢（上层靠 rx_req 及时读）

   fifo_ctrl fifo
     (
      .clk(clk), .rst(rst),
      .wdata(rx_data),
      .rdata(fifo_rdata),
      .req_wr(fifo_wr),
      .req_rd(fifo_rd),
      .is_full(fifo_full),
      .is_empty(fifo_empty)
      );

   assign rx_req = ~fifo_empty;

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
