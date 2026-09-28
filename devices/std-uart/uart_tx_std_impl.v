//=============================================================================
// uart_tx_std_impl.v -- 标准字节发送器（输出关在寄存器里，线上不会冒毛刺）
//
// 为什么要换掉 devices/uart/uart-tx.v
// ----------------------------------
//   那个版本的数据通路是**组合**输出:
//
//       wire [15:0] data_buf = {6'b111111, data, 1'b0, 1'b1};
//       assign tx = data_buf[status];          // ← 用一个 4 位计数器当下标
//
//   status 是 4 位, 每次只前进一格, 但它落在低位上时会**多位同时翻转**:
//   10(1010) -> 0(0000) 就是 bit3 和 bit1 一起下降; 中间态会瞬时选中
//   data_buf[8] 或 data_buf[2] —— **两者都等于上一个字节的 data[0]**。
//   上一位 data[0] 恰好是 0 时, 空闲线上就冒出一个窄低脉冲。
//
//   这个脉冲紧挨着下一个字节的起始位, PC 侧 UART 会把它当成起始位, 于是整字节
//   早采一位: 0x14 收成 0x28(左移一位, bit0 采到起始位的 0), 多项式校验失败。
//   实测的"偶发单字节错误"就是这个 —— 概率性是因为毛刺只有几 ns, 能不能被
//   16 倍过采样抓到看运气。
//
//   本模块的做法是把发送位直接放在**一个寄存器位**上:
//
//       reg [9:0] sh;              // {停止位1, d7..d0, 起始位0}
//       assign tx = sh[0];         // 单比特, 无组合译码 -> 无毛刺
//
//   每个位周期结束时整体右移一格, 一切变化都发生在时钟沿。
//
// 顺带去掉的复杂度
// ----------------
//   原来是挂在握手总线上的从机(写 addr0 数据 / addr1 启动 / addr2 分频), 为此
//   DM 里要维护一个"总线目标 mux"。现在直接 start/data/done, 与
//   uart_rx_std_impl 对称, DM 那边整个 mux 都可以删掉。
//
// 位置与定位
// ----------
//   本文件与 uart_rx_std_impl.v 一起构成 devices/std-uart 里的"标准实现"。
//   引脚级接口(start/data/done), 不和握手总线从机耦合; 模块名带 _std_impl 后缀
//   是为了能和 devices/uart 的 uart_tx 同时编进同一份设计而不重名。
//
// 时序（与 uart_rx_std_impl 一致: 位周期 = RELOAD+1 个 clk）
// ---------------------------------------------------------
//   起始位 -> 8 个数据位(LSB 先) -> 停止位, 每段恰好 RELOAD+1 拍。
//   done 在停止位结束那一拍给一个脉冲; busy 在整帧期间为 1。
//   注意: start 必须是**严格单拍脉冲** —— 发送器发完回到空闲时若 start 还是
//   高的, 会立刻重发同一个字节(实测表现为响应前面多出一个字节)。
//=============================================================================
`timescale 1ns/1ps
module uart_tx_std_impl
  #(
    parameter [15:0] RELOAD = 16'd233   // 位周期 = RELOAD+1 个 clk
    )
  (
   input        clk,
   input        rst,

   input        start,        // 一拍脉冲; 只在 !busy 时有效
   input  [7:0] data,

   output       tx,           // 空闲为高
   output reg   busy,         // 1 = 正在发一帧
   output reg   done          // 停止位结束的一拍脉冲
   );

   localparam S_IDLE  = 1'b0,
              S_SHIFT = 1'b1;

   reg        st;
   reg [15:0] baud;
   reg [3:0]  bitn;           // 已发出的位数 0..9 (0=起始位, 9=停止位)
   reg [9:0]  sh;             // {停止位, d7..d0, 起始位}; 从 sh[0] 开始发

   assign tx = sh[0];         // 单比特寄存器输出 —— 不会有组合毛刺

   always @(posedge clk)
     if (rst) begin
        st   <= S_IDLE;
        sh   <= 10'h3FF;      // 全 1 -> tx 为高(空闲)
        baud <= 16'h0;
        bitn <= 4'h0;
        busy <= 1'b0;
        done <= 1'b0;
     end else begin
        done <= 1'b0;         // 默认是脉冲

        if (st == S_IDLE) begin
           sh <= 10'h3FF;     // 空闲线上保持高
           if (start) begin
              sh   <= {1'b1, data, 1'b0};   // 停止位 | 8 个数据位 | 起始位
              baud <= RELOAD;
              bitn <= 4'h0;
              busy <= 1'b1;
              st   <= S_SHIFT;
           end
        end else begin
           if (baud == 16'h0) begin
              baud <= RELOAD;
              sh   <= {1'b1, sh[9:1]};      // 本位发完, 换下一位
              if (bitn == 4'd9) begin        // 停止位也发完了
                 st   <= S_IDLE;
                 busy <= 1'b0;
                 done <= 1'b1;
              end else
                 bitn <= bitn + 4'h1;
           end else
              baud <= baud - 16'h1;
        end
     end

endmodule
