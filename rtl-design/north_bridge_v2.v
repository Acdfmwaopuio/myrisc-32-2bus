module north_bridge_v2 #
  (
    parameter
   data_digits = 32,
   data_bytes = 4
   )
   (
     input			     clk, rst,	// 只被 owner 锁存用到（其余是纯组合）

    // 主机口 0：CPU / DM
     input wire			     h0_req_valid,
     input wire			     h0_req_we,
     input wire [data_digits - 1:0]  h0_req_addr,
     input wire [data_digits - 1:0]  h0_req_wdata,
     input wire [data_bytes - 1:0]   h0_req_byte_en,
     output reg			     h0_req_ready,
     output reg			     h0_req_done,
     output reg [data_digits - 1:0]  h0_req_rdata,

    // 主机口 1：DMA
     input wire			     h1_req_valid,
     input wire			     h1_req_we,
     input wire [data_digits - 1:0]  h1_req_addr,
     input wire [data_digits - 1:0]  h1_req_wdata,
     input wire [data_bytes - 1:0]   h1_req_byte_en,
     output reg			     h1_req_ready,
     output reg			     h1_req_done,
     output reg [data_digits - 1:0]  h1_req_rdata,

    // 所有权 / 违规上报
     input wire [15:0]		     own,	   // 位号 = 设备号，来自 bus_ctrl_reg
     output reg			     perr_set,	   // 本拍有违例
     output reg [3:0]		     perr_dev,	   // 违规的设备号
     output reg			     perr_is_dma,  // 违规方是 DMA
     output reg			     perr_is_cpu,  // 违规方是 CPU/DM

     output wire		     h0_nodev,	   // h0 的地址没命中任何设备 = 未分配
     output wire		     h0_viol,	   // h0 撞了归 DMA 的设备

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

     output wire			     d11_valid,
     output wire			     d11_we,
     output wire [data_bytes - 1:0]  d11_byte_en,
     output wire [data_digits - 1:0] d11_addr,
     output wire [data_digits - 1:0] d11_wdata,
     input wire			     d11_ready,
     input wire			     d11_done,
     input wire [data_digits - 1:0]  d11_rdata,

     output wire			     d12_valid,
     output wire			     d12_we,
     output wire [data_bytes - 1:0]  d12_byte_en,
     output wire [data_digits - 1:0] d12_addr,
     output wire [data_digits - 1:0] d12_wdata,
     input wire			     d12_ready,
     input wire			     d12_done,
     input wire [data_digits - 1:0]  d12_rdata
   );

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

   reg [N_DEV-1:0] h0_sel;
   reg [N_DEV-1:0] h1_sel;

   task decode_addr;
      input  [data_digits - 1:0] a;
      output reg [N_DEV - 1:0]	 sel;
      begin
         // 低 16K：block0 @0x0000_0000
         sel[D_BLOCK0] = (a[31:14] == 18'h0_0000);

         sel[D_DATA1]  = (a[31:14] == 18'h0_0001) && !a[13];   // 0x4000-0x5FFF
         sel[D_DATA2]  = (a[31:14] == 18'h0_0001) &&  a[13];   // 0x6000-0x7FFF
         sel[D_DATA3]  = (a[31:14] == 18'h0_0002) && !a[13];   // 0x8000-0x9FFF
         sel[D_DATA4]  = (a[31:14] == 18'h0_0002) &&  a[13];   // 0xA000-0xBFFF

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

   wire [N_DEV-1:0] own_eff = {1'b0, own[11], 1'b0, 1'b0, 1'b0, own[7], own[6],
                          1'b0, own[4], own[3], own[2], own[1], 1'b0};

   wire [N_DEV-1:0] dev_valid;

   reg [N_DEV-1:0] own_lat;

   always @(posedge clk) begin
      if (rst) own_lat <= {N_DEV{1'b0}};	// 复位 = 全归 CPU
      else     own_lat <= dev_valid ? own_lat : own_eff;
   end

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

   assign h0_nodev = h0_req_valid && (h0_sel == {N_DEV{1'b0}});
   assign h0_viol  = h0_req_valid && (|viol_h0);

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
