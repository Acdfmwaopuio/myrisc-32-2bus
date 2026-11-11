//=============================================================================
// fifo_ctrl.v —— 2048 深 × 8 位 FIFO（用一块 18Kb BSRAM 的 dualport_mem）
//
//   · 11 位读写指针 + 2048 深存储器 ⇒ **可用容量 2047**（满判据浪费 1 格，
//     见下面的"指针语义"）
//   · 读口是**寄存输出**：rdata 比读指针晚一拍（BSRAM 的读就是同步的）
//   · is_full / is_empty 是组合的，直接门 wr / rd 使能
//   · buf_remain 输出**剩余可写字节数**（空 = 2047、满 = 0），给上层做
//     "还能再塞几个"的判断（uart_dev 把它接到 +0x0C 的只读寄存器）
//
//   使用者：devices/std-uart/uart_dev.v 的 RX / TX 各一块。
//   自测：devices/fifo/tb.v（`cd devices/fifo && iverilog ...` 见文件头）。
//=============================================================================
module fifo_ctrl
(
 input [7:0]   wdata,
 output [7:0]  rdata,
 input	       req_wr, req_rd,
	       clk, rst,
 output	       is_full, is_empty,
 output [10:0] buf_remain
);

   reg [10:0] queue_head, queue_tail;

   // =========================================================================
   // 指针语义（**看名字容易反**，改之前先读这段）
   // =========================================================================
   //   queue_tail = **写**指针（下面 dualport_mem 的 addr1 / 写口）
   //   queue_head = **读**指针（addr2 / 读口）
   //   队尾（tail）进、队首（head）出，于是：
   //
   //       已用字节数   used       = queue_tail - queue_head     （0..2047）
   //       剩余可写字节 buf_remain = 2047 - used                （2047..0）
   //
   //   ⚠ 别写成 `queue_head - queue_tail`：那是 (2048-used) mod 2048 —— 方向
   //     是**反的**，而且空时还会跳回 0（空=0、1 个字节=2047、满=1）。名字叫
   //     remain 时，调用者会按"空=2047"去判断，结果全是差一的 —— 2026-11 踩过。
   // =========================================================================

   // 剩余可写字节数：空 = 2047、满 = 0。
   //   2047 - (tail - head) 在 11 位下等价于 head + ~tail（`2047-X` 就是按位
   //   取反）。这里保持"减两次"的写法，是因为实测这条锥很短（见下面"深度"），
   //   没必要为省一级去改一个已验证过的表达式；真想改成单加法器就写
   //   `assign buf_remain = queue_head + ~queue_tail;`，逐位等价。
   //
   //   ⚠ 是 2047 不是 2048：满判据浪费 1 格（used == 2047 即满），所以真实
   //     可再写入量就是 2047；写 2048 还会撑爆 11 位端口。
   //   ⚠ 深度：make full 配置下实测从 queue_head/queue_tail 出发最长 10 级等效
   //     （到 uart_dev 的 rdata_lat / 中断聚合），全设计最差 26 级，余量充足。
   //     以后若拿它去门**控制逻辑**（例如 buf_remain < watermark 直接进
   //     tx_ready），那条锥会变长，届时再复核或把这作者寄存器化。
   assign buf_remain = 11'd2047 - (queue_tail - queue_head);

   // 满 = 剩余可写量为 0 ⇔ queue_head == queue_tail + 1（11 位回绕）。
   //   与旧写法 `queue_head == (queue_tail + 1'b1)` **逐位等价**，改成从
   //   buf_remain 派生只是让"满"只有一个定义。
   //   回归：devices/fifo/tb.v；等价性由全 2048 种差值的扫描守住。
   //   ⚠ 旧注释里那个宽度坑仍然成立：如果哪天又写回 `queue_tail + 1`
   //     （1 是 32 位整数），比较会扩成 32 位，tail==2047 时 tail+1==2048
   //     而 head 最大 2047，is_full **永远不为真** —— 队尾一回绕就把满判成
   //     空、数据全丢。常量一律带宽度：`+ 1'b1` / `11'd1`。
   assign is_full  = buf_remain == 11'b0;
   assign is_empty = queue_head == queue_tail;

   wire wr = req_wr && !is_full;
   wire rd = req_rd && !is_empty;

   // =========================================================================
   // 复位只清**指针寄存器**，存储体不复位（这不是缺陷，是 BSRAM 的物理事实）
   // =========================================================================
   //   · 下面那个 always 块复位的是 queue_head / queue_tail 两个寄存器；
   //   · dualport_mem 的存储体 `mem` **没有复位路径**（BSRAM 逻辑上无法复位），
   //     dual_port_mem.v 里的 `initial` 只对仿真有效。
   //
   //   功能上不需要清存储体：空/满/剩余量全看指针，旧内容在写指针覆盖之前
   //   不会被读出来；空时上层读 DATA 由 rx_req 门控（返回 0），dout 里的旧值
   //   也不会被带出去。
   //   ⚠ 任何仿真/板测都**不要**假设"复位后 mem 是 0"或"复位后 FIFO 里没有
   //     数据"—— 后者取决于**是哪个 rst**：SoC 的 rst 会清指针，而调试模块的
   //     0x32 RESET 只复位 CPU（uart_dev 收的是 SoC rst），指针不动，遗留字节
   //     仍然算数（2026-11 板上实测：DM RESET 后 RXREM 读回 2010）。
   // =========================================================================
   
   // ⚠ 用非阻塞 `<=`：queue_head / queue_tail 又是 dualport_mem 的读/写地址，
   //   用阻塞 `++` 会让"本拍用的是旧地址还是新地址"取决于 always 块的执行顺序
   //   （同一 posedge 上未定义）。详见 dual_port_mem.v 的说明。
   always@(posedge clk)begin
      if(rst)begin
	 queue_head <= 0;
	 queue_tail <= 0;
      end else begin
	 if(rd) queue_head <= queue_head + 1'b1;
	 if(wr) queue_tail <= queue_tail + 1'b1;
      end
   end
   dualport_mem mem(.clk(clk),
		    .rst(rst),
		    //写端口
		    .addr1(queue_tail), //队尾写入
		    .din(wdata),
		    .we(wr), 
		    //读端口
		    .addr2(queue_head), //队首读出
		    .dout(rdata)		    	    
		    );
   
endmodule
