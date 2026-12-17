module hsbus_timer_pair #
  (
   parameter data_digits = 32
   )
   (
    input wire				clk,
    input wire				rst,

    // 握手总线从机口（与 gpio_reg.v 同名同序）
    input wire				req_valid,
    input wire				req_we,		// 1 = 写，0 = 读
    input wire [data_digits-1:0]	req_addr,
    input wire [data_digits-1:0]	req_wdata,

    output wire [data_digits-1:0]	req_rdata,
    output wire				req_ready,
    output wire				req_done,

    // 两个通道各自的事件输入（CTRL.SRC=1 时用）
    input wire				cnt_in0,
    input wire				cnt_in1,

    // 两个通道各自的输出
    output wire				irq0,
    output wire				irq1,
    output wire				tick0,
    output wire				tick1
    );

   wire hole = req_addr[5];			// 0x20..0x3C：未实现
   wire ch1  = req_addr[4];			// 0x10..0x1C：通道 1
   wire ch0  = ~req_addr[4];

   wire hit  = req_valid && ~hole;

   localparam [data_digits-1:0] CH_SEL_BIT = {{(data_digits-5){1'b0}}, 1'b1, 4'b0};
   wire [data_digits-1:0] ch_addr = req_addr & ~CH_SEL_BIT;

   wire [data_digits-1:0] rd0, rd1;

   hsbus_timer u_ch0(.clk(clk), .rst(rst),
               .req_valid(hit && ch0), .req_we(req_we),
               .req_addr(ch_addr), .req_wdata(req_wdata),
               .req_rdata(rd0), .req_ready(), .req_done(),
               .cnt_in(cnt_in0),
               .irq(irq0), .tick(tick0));

   hsbus_timer u_ch1(.clk(clk), .rst(rst),
               .req_valid(hit && ch1), .req_we(req_we),
               .req_addr(ch_addr), .req_wdata(req_wdata),
               .req_rdata(rd1), .req_ready(), .req_done(),
               .cnt_in(cnt_in1),
               .irq(irq1), .tick(tick1));

   /* 回读：选中的通道；空槽/未选中给 0（绝不把别通道的数据漏出去） */
   assign req_rdata = ~hit      ? {data_digits{1'b0}} :
                      ch1       ? rd1 :
                                  rd0;

   assign req_ready = 1'b1;		// 单周期设备：随时可接单
   assign req_done  = req_valid;	// 与事务绑定（空槽也是"一笔完成的错误事务"）

endmodule
