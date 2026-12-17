module gpio_reg #
  (
   parameter data_digits = 32,
   parameter gpio_w      = 8
   )
   (
    input			     clk,
    input			     rst,

    input wire			     req_valid,
    input wire			     req_we,	// 写使能，低电平为读取
    input wire [data_digits-1:0]     req_addr,
    input wire [data_digits-1:0]     req_wdata,

    output reg [data_digits-1:0]     req_rdata,
    output wire			     req_ready,
    output wire			     req_done,

    // P0：原来那一个 8 位准双向口（板级接排针/板载外设，见 tops/dbg/dbg.cst）
    inout wire [gpio_w-1:0]	     gpio0,
    // P1：同一设备里的第二个 8 位准双向口。
    //   本板卡把 P1[5:0] 接到板载 TF 卡槽、P1[7:6] 引到排针（见 tops/dbg/dbg.cst）。
    inout wire [gpio_w-1:0]	     gpio1,

    output wire [gpio_w-1:0]	     odr0_out,
    output wire [gpio_w-1:0]	     odr1_out,

    output wire [gpio_w-1:0]	     idr0_out,
    output wire [gpio_w-1:0]	     idr1_out
    );

   localparam [2:0] R_ODR0 = 3'd0,	// +0x00
                    R_IDR0 = 3'd1,	// +0x04
                    R_ODR1 = 3'd2,	// +0x08
                    R_IDR1 = 3'd3;	// +0x0C

   wire [2:0] reg_idx = req_addr[4:2];

   reg [gpio_w-1:0] odr0 = {gpio_w{1'b0}};
   reg [gpio_w-1:0] odr1 = {gpio_w{1'b0}};

   /* 引脚采样：两级同步（两口各一份） */
   reg [gpio_w-1:0] idr0_meta = {gpio_w{1'b0}};
   reg [gpio_w-1:0] idr0      = {gpio_w{1'b0}};
   reg [gpio_w-1:0] idr1_meta = {gpio_w{1'b0}};
   reg [gpio_w-1:0] idr1      = {gpio_w{1'b0}};

   always @(posedge clk)
     if (rst) begin
        idr0_meta <= {gpio_w{1'b0}};
        idr0      <= {gpio_w{1'b0}};
        idr1_meta <= {gpio_w{1'b0}};
        idr1      <= {gpio_w{1'b0}};
     end else begin
        idr0_meta <= gpio0;		// 第一级（可能亚稳）
        idr0      <= idr0_meta;		// 第二级（已稳定）
        idr1_meta <= gpio1;
        idr1      <= idr1_meta;
     end

   /* 写：只有 ODR，幂等，所以不做 in_txn 保护（见文件头） */
   wire wr_ok = req_valid && req_we;

   always @(posedge clk)
     if (rst) begin
        odr0 <= {gpio_w{1'b0}};
        odr1 <= {gpio_w{1'b0}};
     end else if (wr_ok) begin
        case (reg_idx)
          R_ODR0:  odr0 <= req_wdata[gpio_w-1:0];
          R_ODR1:  odr1 <= req_wdata[gpio_w-1:0];
          default: ;	// 未实现的偏移：写忽略（连 W1C 都不该动）
        endcase
     end

   genvar p0i, p1i;
   generate
      for (p0i = 0; p0i < gpio_w; p0i = p0i + 1) begin : g_pad0
         assign gpio0[p0i] = odr0[p0i] ? 1'bz : 1'b0;
      end
   endgenerate
   generate
      for (p1i = 0; p1i < gpio_w; p1i = p1i + 1) begin : g_pad1
         assign gpio1[p1i] = odr1[p1i] ? 1'bz : 1'b0;
      end
   endgenerate

   // ODR 镜像（组合）：与上面那个三态门**同源**，所以两者永远一致
   assign odr0_out = odr0;
   assign odr1_out = odr1;

   // IDR 镜像（组合）：给片上外设当输入用，取的是**同步后的引脚电平**（见端口注释）
   assign idr0_out = idr0;
   assign idr1_out = idr1;

   /* 回读（组合；主机在 done 那拍采样） */
   always @(*) begin
      case (reg_idx)
        R_ODR0:  req_rdata = {{(data_digits-gpio_w){1'b0}}, odr0};
        R_IDR0:  req_rdata = {{(data_digits-gpio_w){1'b0}}, idr0};
        R_ODR1:  req_rdata = {{(data_digits-gpio_w){1'b0}}, odr1};
        R_IDR1:  req_rdata = {{(data_digits-gpio_w){1'b0}}, idr1};
        default: req_rdata = {data_digits{1'b0}};	// 未实现的偏移：读 0
      endcase
   end

   assign req_ready = 1'b1;		// 单周期设备：随时可接单
   assign req_done  = req_valid;	// 与事务绑定（不要写成恒 1）

endmodule
