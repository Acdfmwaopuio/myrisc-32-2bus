module uart_dev
  (
   input	     clk,
   input	     rst,

   // 总线从机口（北桥的设备端口）
   input	     req_valid,
   input	     req_we,
   input [31:0]	     req_addr,
   input [31:0]	     req_wdata,
   output wire [31:0] req_rdata,
   output wire	     req_ready,
   output wire	     req_done,

   // 串口
   output	     tx,
   input	     rx,

   // 给中断 / DMA 流控用的两态
   output wire	     rx_req,		// RX FIFO 非空 = 可以读
   output wire	     tx_ready,		// TX FIFO 未满 = 可以写

   // 发送完成（电平）：TX FIFO 空 且 发送器不在发
   //   注意它和 tx_ready 不是一回事：tx_ready 在发送过程中也是 1（FIFO 有空间），
   //   tx_empty 要等最后一个字节的停止位发完才变 1。
   output wire	     tx_empty,

   output wire	     irq_rx,
   output wire	     irq_tx,

   output wire	     baud_clk
   );

   /* 寄存器选择 */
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

   reg [15:0] div = 16'd116;

   reg        rx_fifo_rd;		// 向 RX FIFO 发一次弹出请求
   reg        tx_fifo_wr;	// 向 TX FIFO 推一个字节（一拍脉冲）
   reg [7:0]  tx_fifo_wdata;	// 与 tx_fifo_wr 同拍有效

   // 子模块之间的内部信号（**提前声明**：Verilog 的过程块要求先用后声明
   // 会报 "Unable to bind"；模块级 wire 虽然顺序无关，但为一致起见全放这里）
   wire       tx_busy, tx_done;
   wire [7:0] rx_data;
   wire       rx_valid;
   wire [7:0] rx_fifo_rdata;
   wire       rx_fifo_full, rx_fifo_empty;
   wire [10:0] rx_fifo_remain;		// RX FIFO 剩余可接收字节数（2047..0）

   // TX FIFO（第二块 fifo_ctrl；写侧/读侧都在下面的 TX 段里）
   wire [7:0] tx_fifo_rdata;
   wire       tx_fifo_full, tx_fifo_empty;
   wire [10:0] tx_fifo_remain;		// TX FIFO 剩余可写字节数（2047..0）
   wire       tx_fifo_rd;
   wire       tx_start;
   reg        tx_rdy;			// dout 已跟上队首（见 TX 段的注释）

   // 中断水位（+0x18 / +0x1C）：复位值 = 排空 / 收满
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

   /* 状态机：S_IDLE -> S_DONE（读 DATA 也是两拍：本拍收 dout + 发弹出请求） */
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
		      if (rx_req) begin
			 rdata_lat  <= {24'h0, rx_fifo_rdata};
			 rx_fifo_rd <= 1'b1;	// 下一拍 FIFO 弹一个（恰好一个）
		      end else begin
			 rdata_lat <= 32'h0;	// 空读回 0，不弹
		      end
		   end

		   {1'b1, R_DATA}: begin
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
		   {1'b0, R_TXREM}: rdata_lat <= {21'h0, tx_fifo_remain};
		   {1'b0, R_RXREM}: rdata_lat <= {21'h0, rx_fifo_remain};
		   {1'b0, R_FICAP}: rdata_lat <= {21'h0, FIFO_CAP};
		   // 中断水位：可读可写（写 = 改中断触发点）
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

   /* 串口本体：与 DM 共用同一份 std-uart 实现 */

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

   /* RX FIFO：devices/fifo/（2048 字节存储、2047 可用，一块 18Kb BSRAM） */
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

   /* TX FIFO：与 RX 共用同一份 devices/fifo/ 实现（2048 深、2047 可用） */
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
