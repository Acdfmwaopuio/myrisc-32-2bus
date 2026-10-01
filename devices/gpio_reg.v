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

    inout wire [gpio_w-1:0]	     gpio,	// 8 位准双向引脚

    // ODR 镜像输出：把"这几位现在驱的是什么"引出去给板级复用（本次用途 = LED 指示）。
    // ⚠ 给的是 **ODR**（写进去的值），不是引脚电平。准双向"写 1 = 释放"，引脚此时
    //   是高阻，若拿引脚去驱动 LED，关灯态会残留一条 3.3V -> 电阻 -> LED -> 引脚的
    //   通路，灯会微微亮。ODR 是确定的 0/1，配推挽输出才是驱动 LED 的正确信号源。
    output wire [gpio_w-1:0]	     odr_out,

    // IDR 镜像输出：**已经过两级同步的引脚真实电平**，给"要把这根脚当输入用"的
    // 片上外设（本次用途 = 定时器的计数输入，见 soc_v2.v 的 cnt_in0/1）。
    // 为什么必须用 IDR 而不是 ODR：ODR 是"我要驱什么"，写 1 时引脚是释放的、
    //   真正的电平由外部决定 —— 拿 ODR 当输入等于对着自己的输出计数。
    // 为什么用**这个**而不是让 soc 直接连引脚：idr 已经同步过了，外设拿到的
    //   就是干净的 clk 域信号；而且 idr 是模块内部 reg，引出来比让上层去掏
    //   子模块内部信号干净（层次引用在 RTL 里是坏味道）。
    output wire [gpio_w-1:0]	     idr_out
    );

   //========================================================================
   // 寄存器偏移：按 addr[4:2] 精确译码，其余偏移读 0、写忽略
   //   （只用 addr[2] 一位的话 0xFFFF_F80C 会别名到 ODR —— 正是"松译码"要防的）
   //========================================================================
   localparam [2:0] R_ODR = 3'd0,	// +0x00
                    R_IDR = 3'd1;	// +0x04

   wire [2:0] reg_idx = req_addr[4:2];
   wire       sel_odr = (reg_idx == R_ODR);

   //声明时给初值：复位还没来之前仿真里也是确定值
   //  ⚠ 复位 ODR = 0 = **全部强驱动拉低**。这是准双向口的固有可能：
   //    没有方向寄存器，就没有"上电不驱动"这个状态。好在这 8 个脚现在接的
   //    都是别人的输入（I2S/LCD/WS2812 的输入脚）或排针，拉低无害；
   //    但如果以后往这些脚上挂"会被别人驱动的网络"，就要琢磨一下上电瞬间
   //    两拍强低会不会有问题（软上拉/复位默认高就得另想办法）。
   reg [gpio_w-1:0] odr = {gpio_w{1'b0}};

   //========================================================================
   // 引脚采样：两级同步
   //========================================================================
   reg [gpio_w-1:0] idr_meta = {gpio_w{1'b0}};
   reg [gpio_w-1:0] idr      = {gpio_w{1'b0}};

   always @(posedge clk)
     if (rst) begin
        idr_meta <= {gpio_w{1'b0}};
        idr      <= {gpio_w{1'b0}};
     end else begin
        idr_meta <= gpio;		// 第一级（可能亚稳）
        idr      <= idr_meta;		// 第二级（已稳定）
     end

   //========================================================================
   // 写：只有 ODR，幂等，所以不做 in_txn 保护（见文件头）
   //========================================================================
   wire wr_ok = req_valid && req_we;

   always @(posedge clk)
     if (rst)
       odr <= {gpio_w{1'b0}};
     else if (wr_ok && sel_odr)
       odr <= req_wdata[gpio_w-1:0];
   // 未实现的偏移：写忽略（连 W1C 都不该动）

   //========================================================================
   // 输出级：准双向 —— 写 0 强拉低，写 1 释放（交给弱上拉/外部）
   //   每位一个独立的三态门，所以 8 位互不影响（可以有的一高一低）。
   //   synth_gowin 会为每一位映射一个 IOBUF，OE = ~odr[i]。
   //========================================================================
   genvar pi;
   generate
      for (pi = 0; pi < gpio_w; pi = pi + 1) begin : g_pad
         assign gpio[pi] = odr[pi] ? 1'bz : 1'b0;
      end
   endgenerate

   // ODR 镜像（组合）：与上面那个三态门**同源**，所以两者永远一致
   assign odr_out = odr;

   // IDR 镜像（组合）：给片上外设当输入用，取的是**同步后的引脚电平**（见端口注释）
   assign idr_out = idr;

   //========================================================================
   // 回读（组合；主机在 done 那拍采样）
   //========================================================================
   always @(*) begin
      case (reg_idx)
        R_ODR:   req_rdata = {{(data_digits-gpio_w){1'b0}}, odr};
        R_IDR:   req_rdata = {{(data_digits-gpio_w){1'b0}}, idr};
        default: req_rdata = {data_digits{1'b0}};	// 未实现的偏移：读 0
      endcase
   end

   assign req_ready = 1'b1;		// 单周期设备：随时可接单
   assign req_done  = req_valid;	// 与事务绑定（不要写成恒 1）

endmodule
