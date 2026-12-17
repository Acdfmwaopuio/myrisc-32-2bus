module hsbus_timer #
  (
   parameter data_digits = 32
   )
   (
    input wire			 clk,
    input wire			 rst,

    // 握手总线从机口（与 gpio_reg.v 同名同序）
    input wire			 req_valid,
    input wire			 req_we, // 1 = 写，0 = 读
    input wire [data_digits-1:0] req_addr,
    input wire [data_digits-1:0] req_wdata,

    output reg [data_digits-1:0] req_rdata,
    output wire			 req_ready,
    output wire			 req_done,

    // 计数器模式的事件输入（SRC=0 时用不到）
    input wire			 cnt_in,

    // 定时器/计数器对外
    output wire			 irq,	 // 电平中断：IE && EXPIRED
    output wire			 tick	 // 到期脉冲，一个 clk 宽
    );

   /* 寄存器译码：addr[4:2]（8 槽，用 0..3），其余偏移读 0 / 写忽略 */
   localparam [2:0] R_CTRL   = 3'd0,	// +0x00
                    R_LOAD   = 3'd1,	// +0x04
                    R_COUNT  = 3'd2,	// +0x08
                    R_STATUS = 3'd3;	// +0x0C

   wire [2:0] reg_idx = req_addr[4:2];

   wire	      wr = req_valid && req_we;
   wire	      sel_count = (reg_idx == R_COUNT);

   // 声明时给初值：复位还没来之前仿真里也是确定值（gpio_reg.v 同样的理由）
   reg [4:0]  ctrl   = 5'd0;
   reg [31:0] load   = 32'd0;
   reg [31:0] count  = 32'd0;
   reg        flag   = 1'b0;
   reg        tick_r = 1'b0;

   wire en      = ctrl[0];
   wire per     = ctrl[1];
   wire ie      = ctrl[2];
   wire src_ext = ctrl[3];		// 1 = 外部边沿当计数源
   wire edge_neg = ctrl[4];		// 1 = 下降沿

   /* 事件输入：两级同步 + 一拍延迟做沿检测（异步输入不能直接进比较器） */
   reg [1:0] cnt_sync = 2'b00;
   reg       cnt_d    = 1'b0;

   always @(posedge clk)
     if (rst) begin
        cnt_sync <= 2'b00;
        cnt_d    <= 1'b0;
     end else begin
        cnt_sync <= {cnt_sync[0], cnt_in};	// 第一级可能亚稳，第二级已稳定
        cnt_d    <= cnt_sync[1];
     end

   wire evt_rise =  cnt_sync[1] & ~cnt_d;
   wire evt_fall = ~cnt_sync[1] &  cnt_d;
   wire evt      = edge_neg ? evt_fall : evt_rise;

   wire step = en && (src_ext ? evt : 1'b1);

   // 本步之后就到 0（定时器模式等价于原来的"已到 0 / 下一拍到 0"）
   wire expire = step && (count <= 32'd1);

   assign tick = tick_r;
   assign irq  = ie && flag;

   always @(posedge clk)
     if (rst) begin
        ctrl   <= 5'd0;
        load   <= 32'd0;
        count  <= 32'd0;
        flag   <= 1'b0;
        tick_r <= 1'b0;
     end else begin
        tick_r <= 1'b0;			// 默认：脉冲只有一拍

        // (1) 总线写（本拍被显式写过的寄存器）
        if (wr)
          case (reg_idx)
            R_CTRL: begin
               ctrl <= req_wdata[4:0];
               // 0→1 使能且 COUNT 为空闲的 0：自动装载 LOAD（语义 2）
               if (!ctrl[0] && req_wdata[0] && (count == 32'd0))
                 count <= load;
            end
            R_LOAD:   load  <= req_wdata;
            R_COUNT:  count <= req_wdata;			// 直接设定剩余时间/当前值
            R_STATUS: flag  <= flag & ~req_wdata[0];	// W1C
            default:  ;					// 未实现的槽：写忽略
          endcase

        // (2) 计数核心：本拍写 COUNT 就不走（写优先）
        if (step && !(wr && sel_count)) begin
           if (expire) begin
              // 到期优先于 (1) 里的 W1C（语义 4）
              flag   <= 1'b1;
              tick_r <= 1'b1;
              count  <= per ? load : 32'd0;
              if (!per)
                ctrl[0] <= 1'b0;		// 单次：自动停
           end else begin
              count <= count - 32'd1;
           end
        end
     end

   always@(*)
     case(reg_idx) 
       R_CTRL:   req_rdata = {{(data_digits-5){1'b0}}, ctrl};
       R_LOAD:   req_rdata = load;
       R_COUNT:  req_rdata = count ;
       R_STATUS: req_rdata = {{(data_digits-1){1'b0}}, flag};
       default: req_rdata = {data_digits{1'b0}};	// 未实现的槽：读 0
     endcase

   assign req_ready = 1'b1;		// 单周期设备：随时可接单
   assign req_done  = req_valid;	// 与事务绑定（不要写成恒 1）

endmodule
