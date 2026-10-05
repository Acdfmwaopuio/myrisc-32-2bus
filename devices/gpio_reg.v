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

    // ODR 镜像输出：把"这几位现在驱的是什么"引出去给板级复用（本次用途 = LED 指示）。
    // ⚠ 给的是 **ODR**（写进去的值），不是引脚电平。准双向"写 1 = 释放"，引脚此时
    //   是高阻，若拿引脚去驱动 LED，关灯态会残留一条 3.3V -> 电阻 -> LED -> 引脚的
    //   通路，灯会微微亮。ODR 是确定的 0/1，配推挽输出才是驱动 LED 的正确信号源。
    output wire [gpio_w-1:0]	     odr0_out,
    output wire [gpio_w-1:0]	     odr1_out,

    // IDR 镜像输出：**已经过两级同步的引脚真实电平**，给"要把这根脚当输入用"的
    // 片上外设（本次用途 = 定时器的计数输入，见 soc_v2.v 的 cnt_in0/1）。
    // 为什么必须用 IDR 而不是 ODR：ODR 是"我要驱什么"，写 1 时引脚是释放的、
    //   真正的电平由外部决定 —— 拿 ODR 当输入等于对着自己的输出计数。
    // 为什么用**这个**而不是让 soc 直接连引脚：idr 已经同步过了，外设拿到的
    //   就是干净的 clk 域信号；而且 idr 是模块内部 reg，引出来比让上层去掏
    //   子模块内部信号干净（层次引用在 RTL 里是坏味道）。
    output wire [gpio_w-1:0]	     idr0_out,
    output wire [gpio_w-1:0]	     idr1_out
    );

   //========================================================================
   // 寄存器偏移：按 addr[4:2] 精确译码，其余偏移读 0、写忽略
   //   （只用 addr[2] 一位的话 0xFFFF_F80C 会别名到 ODR —— 正是"松译码"要防的）
   //
   //   设备 7（北桥按 addr[14:10] 译码）的窗口是整个 0xFFFF_F800 槽，所以
   //   P1 的 +0x08/+0x0C **不用动北桥**，只是在同一个从机口里多两个寄存器。
   //========================================================================
   localparam [2:0] R_ODR0 = 3'd0,	// +0x00
                    R_IDR0 = 3'd1,	// +0x04
                    R_ODR1 = 3'd2,	// +0x08
                    R_IDR1 = 3'd3;	// +0x0C

   wire [2:0] reg_idx = req_addr[4:2];

   //声明时给初值：复位还没来之前仿真里也是确定值
   //  ⚠ 复位 ODR = 0 = **全部强驱动拉低**。这是准双向口的固有可能：
   //    没有方向寄存器，就没有"上电不驱动"这个状态。P0 那 8 个脚接的
   //    都是别人的输入（I2S/LCD/WS2812 的输入脚）或排针，拉低无害；
   //    P1 接的是 TF 卡槽，复位那几拍会把 CLK/CMD/DAT 强拉低，软件初始化
   //    时再释放 —— SD 卡上电要求 CS 保持高 74 个时钟，这里要靠软件
   //    尽早把 ODR1 全置 1（见 devices/sd-spi/sd_pins.h 的说明）。
   reg [gpio_w-1:0] odr0 = {gpio_w{1'b0}};
   reg [gpio_w-1:0] odr1 = {gpio_w{1'b0}};

   //========================================================================
   // 引脚采样：两级同步（两口各一份）
   //========================================================================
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

   //========================================================================
   // 写：只有 ODR，幂等，所以不做 in_txn 保护（见文件头）
   //========================================================================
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

   //========================================================================
   // 输出级：准双向 —— 写 0 强拉低，写 1 释放（交给弱上拉/外部）
   //   每位一个独立的三态门，所以 8 位互不影响（可以有的一高一低）。
   //   synth_gowin 会为每一位映射一个 IOBUF，OE = ~odr[i]。
   //========================================================================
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

   //========================================================================
   // 回读（组合；主机在 done 那拍采样）
   //========================================================================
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
