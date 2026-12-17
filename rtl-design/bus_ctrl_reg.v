module bus_ctrl_reg #(
   parameter data_digits = 32
)(
   input                        clk,
   input                        rst,

   // 总线从机口（CPU/DM 侧；北桥掩码后仍是完整地址，靠 addr[2] 分寄存器）
   input                        req_valid,
   input                        req_we,
   input [data_digits-1:0]      req_addr,
   input [data_digits-1:0]      req_wdata,
   output reg [data_digits-1:0] req_rdata,
   output wire                  req_ready,   // 恒 1（单周期从机）
   output wire                  req_done,    // = req_valid（与事务绑定，不写恒 1）

   // 配置输出：给北桥的设备端口 mux
   output reg [15:0]            own,

   // 违规上报：来自北桥（组合，与被拒绝的那一拍同拍）
   input                        perr_set,
   input [3:0]                  perr_dev,
   input                        perr_is_dma,
   input                        perr_is_cpu
);

   localparam [15:0] OWN_WR_MASK = 16'b0000_1000_1101_1110;   // 0x08DE（bit11 = SDRAM 数据窗口）

   wire [2:0] reg_idx  = req_addr[4:2];
   wire       sel_own  = (reg_idx == 3'd0);	// +0x00
   wire       sel_perr = (reg_idx == 3'd1);	// +0x04
   wire       sel_reg  = sel_own || sel_perr;	// 已实现的偏移

   // PERR 的粘滞字段；valid 位就代表"至少发生过一次违规"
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

         // 1) 软件写（放在违规记录之前：违规记录是"后到的事件"，优先级更高）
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

         // 2) 违规记录：粘滞，直到软件写 1 清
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

   always @(*) begin
      if (sel_own)
        req_rdata = {16'h0, own};
      else if (sel_perr)
        req_rdata = {p_valid, 8'b0, p_mem, p_cpu, p_dma, p_dev};
      else
        req_rdata = 32'h0;		// 未实现的偏移：读 0
   end

endmodule
