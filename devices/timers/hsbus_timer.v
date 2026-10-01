//=============================================================================
// devices/timers/hsbus_timer.v —— **单通道** 32 位定时器 / 计数器，MMIO 从设备
//
// 命名：`hsbus_` = handshake bus 设备前缀（与本目录另一个模块
//   hsbus_timer_pair 一致）。**故意不叫 `timer`**：一是容易和各种工具里的保留字
//   / 库模块撞名（叫起来也歧义），二是 agent/ 下已经有一个未进构建的旧参考实现
//   叫 `hsb_timer`，同名会让人误以为是一回事。
//
// ⚠ 层次关系：本模块是**一个通道**，只占 4 个寄存器偏移（+0x00 .. +0x0C）。
//   两个通道共用一个总线口 = devices/timers/hsbus_timer_pair.v（它把 addr[4] 当
//   通道选择位，再把 addr[4] 清零后**复用本模块**；见那边的注释）。
//   本模块单独挂到北桥的一个设备端口上也完全可以（那就是"只有 1 个定时器"）。
//
// 总线口与 devices/gpio_reg.v 同构：req_valid / req_we(1=写) / req_addr /
// req_wdata → req_rdata / req_ready / req_done。**单周期设备**：req_ready 恒 1，
// req_done = req_valid，读数据组合输出，主机在 done 那拍采样。
//
// 寄存器偏移按 addr[4:2] 精确译码（8 个槽），**只用 0..3**，4..7 读 0 / 写忽略
// —— 严格译码，不做"只看 addr[2]"那种松译码，否则 0x0C 会别名到 ODR 类的坑
// （gpio_reg.v 的注释里记着同一个教训）。
//
// ── 寄存器映射（偏移 / 位）────────────────────────────────────────────────
//   +0x00 CTRL   [0] EN     1 = 计数中；0 = 暂停（COUNT 保持不动）
//                [1] MODE   0 = 单次(one-shot)；1 = 周期(periodic)
//                [2] IE     1 = 允许中断输出到 irq
//                [3] SRC    0 = 内部时钟，每 clk 减 1（**定时器**）
//                           1 = 外部 cnt_in 的边沿，每来一个边沿减 1（**计数器**）
//                [4] EDGE   计数器模式的边沿极性：0 = 上升沿，1 = 下降沿
//                           定时器模式（SRC=0）下这一位无意义
//                [31:5] 保留：读 0，写忽略
//   +0x04 LOAD   重载值。周期模式 = 周期；启动时被装载进 COUNT
//   +0x08 COUNT  当前计数值。**可读可写**：写 = 直接设定剩余时间/当前计数
//   +0x0C STATUS [0] EXPIRED 到期标志，**写 1 清除**（W1C）；[31:1] 读 0
//
// ── 计数语义（本文件是唯一定义处，timer-tb.v 按此写）─────────────────────
//   1) 只有 CTRL.EN = 1 时才"走一步"：定时器模式每 clk 一步，计数器模式每个
//      输入边沿一步。EN = 0 就是暂停。
//   2) 写 CTRL 让 EN 由 0→1，且此刻 COUNT == 0（空闲 / 上次已到期）时，
//      **自动把 LOAD 装载进 COUNT** —— 于是"启动"只需写 EN=1 一个动作。
//      COUNT != 0 时再写 EN=1 是**续跑**（不重装），这就是暂停/恢复。
//   3) 减到 0 的那一步（COUNT 归零 / 被重载的那个 posedge）：
//        * STATUS.EXPIRED <= 1（粘滞，直到写 1 清）
//        * tick 输出一个 clk 宽的脉冲（寄存器输出，不是组合脉冲）
//        * 周期模式：COUNT <= LOAD，继续跑；单次模式：COUNT 停在 0，EN 自动清零
//      LOAD = 0 在周期模式下的含义是"每步到期"，不是停摆。
//      ⚠ 计数器模式下 tick 仍然**只在计数到 0 时**出，输入边沿本身不出 tick
//        —— 否则 tick 频率 = 输入频率，谁拿它当中断源谁被打断死。
//   4) 写 COUNT 的那一拍不减（写优先）；"到期置标志"与"写 STATUS 清标志"撞在
//      同一拍时**到期优先** —— 宁可让中断多来一次，也不吞掉一次到期事件。
//      写 LOAD 时若恰好赶上本拍到期的重载，重载用的是 **LOAD 的旧值**（同一
//      always 块里非阻塞赋值的读取语义），所以改周期请在 EN=0 时改。
//   5) irq = IE && EXPIRED，**电平**、粘滞 —— 清标志后才会落，可直接接
//      intr_ctrl 的 irq_lines（电平触发那一路）。
//
// ── 计数器模式（CTRL.SRC=1）的三个必须知道的限制 ─────────────────────────
//   a) cnt_in 是**异步输入**，先过两级同步器再判沿（下面 3 个 FF）。这 3 个 FF
//      不能省：亚稳态直接进 32 位比较器是会出鬼的。
//   b) 于是输入频率有上限：高低电平各要能被 clk 采到至少 2 拍才稳妥
//      （≈ clk/4；本结构实测能到 clk/2，但那是拿时序余量换的）。27 MHz 下
//      取 clk/4 ≈ **6.75 MHz**。数干簧管/按键/流量计（Hz~kHz）远远够用；
//      要测几十 MHz 就得用专用输入寄存器，不是这个结构的活。
//   c) 机械触点的抖动会 **1:1 变成计数**，硬件不做滤波（做滤波就是参数化的
//      稳定窗口计数器，语义会变复杂）。先用软件去抖：反正有 tick 时基。
//
//   典型用法：
//     * 数 N 个脉冲后中断：LOAD=N、MODE=0(单次)、SRC=1、IE=1、写 EN=1
//     * 每 N 个脉冲中断一次：同上但 MODE=1(周期)
//     * 累计计数不中断：  LOAD=0xFFFF_FFFF、MODE=0、IE=0、EN=1，
//                        读 COUNT，总数 = 0xFFFF_FFFF - COUNT（可随时写 COUNT 清零）
//
// ── 为什么用「自减 + 粘滞标志」而不是「自增 + 比较」──────────────────────
//   自减只要一个 32 位减法器加判零，不需要比较寄存器，也不存在"目标值在计数
//   中途被改写后比较语义暧昧"的问题；到期事件天然落在一个确定的拍上。
//   代价是计数器语义下软件要读"剩余量"而不是"已计数量"（见上面的用法）；
//   真需要直接读正数就得再加一个 32 位加法器，那是另一个取舍。
//   （agent/hsb_timer.v 是自增+比较的旧参考实现，另有复位 task 里对 reg 做
//   非阻塞赋值的写法问题，未进构建，不要照抄。）
//
// ── 当前状态 / 接进 SoC 还差什么 ─────────────────────────────────────────
//   本目录只做设备本身，**还没接进 soc_v2.v**，CPU 现在访问不到它。
//   要挂上去：用 hsbus_timer_pair.v（两个通道一个端口）或本模块（单通道），
//   在 north_bridge_v2.v 里加一个设备端口（那里警告过要同时改四处：端口列表、
//   N_DEV、own_eff、两处拼接）并给一个 MMIO 槽号（建议 0xFFFF_D000，
//   addr[14:10]=20；28..31 已被 intr/usart/gpio/dma+ctl 占了），然后在
//   soc_v2.v 里照 gpio_dev 例化；irq/tick、cnt_in 各自接到引脚和 intr_ctrl。
//=============================================================================
module hsbus_timer #
  (
   parameter data_digits = 32
   )
   (
    input wire				clk,
    input wire				rst,

    // ---- 握手总线从机口（与 gpio_reg.v 同名同序）----
    input wire				req_valid,
    input wire				req_we,		// 1 = 写，0 = 读
    input wire [data_digits-1:0]	req_addr,
    input wire [data_digits-1:0]	req_wdata,

    output wire [data_digits-1:0]	req_rdata,
    output wire				req_ready,
    output wire				req_done,

    // ---- 计数器模式的事件输入（SRC=0 时用不到）----
    input wire				cnt_in,

    // ---- 定时器/计数器对外 ----
    output wire				irq,	// 电平中断：IE && EXPIRED
    output wire				tick	// 到期脉冲，一个 clk 宽
    );

   //========================================================================
   // 寄存器译码：addr[4:2]（8 槽，用 0..3），其余偏移读 0 / 写忽略
   //========================================================================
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

   //========================================================================
   // 事件输入：两级同步 + 一拍延迟做沿检测（异步输入不能直接进比较器）
   //========================================================================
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

   //========================================================================
   // 走一步的使能：定时器 = 每拍，计数器 = 每个输入边沿
   //   整个设备只有这一处区分两种模式，后面全部共用。
   //========================================================================
   wire step = en && (src_ext ? evt : 1'b1);

   // 本步之后就到 0（定时器模式等价于原来的"已到 0 / 下一拍到 0"）
   wire expire = step && (count <= 32'd1);

   assign tick = tick_r;
   assign irq  = ie && flag;

   //========================================================================
   // 时序：总线写 + 计数核心
   //   顺序要紧：先算计数，再让总线写覆盖 —— 于是"写 COUNT"天然写优先
   //   （见文件头语义 4）。反之若把计数放后面，写进去的值会被当拍减掉 1。
   //========================================================================
   always @(posedge clk)
     if (rst) begin
        ctrl   <= 5'd0;
        load   <= 32'd0;
        count  <= 32'd0;
        flag   <= 1'b0;
        tick_r <= 1'b0;
     end else begin
        tick_r <= 1'b0;			// 默认：脉冲只有一拍

        // ---- (1) 总线写（本拍被显式写过的寄存器）----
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

        // ---- (2) 计数核心：本拍写 COUNT 就不走（写优先）----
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

   //========================================================================
   // 回读 mux（组合；主机在 done 那拍采样）
   //   ⚠ 这里**故意用 assign + 三目**，不用 `always @(*) case`：声明处的初值
   //     （上面 ctrl=0 那几行）是**不给 always @(*) 发变更通知**的，而复位又只
   //     把它写成同样的 0 —— 于是若本模块第一个事务就是读 CTRL，且 req_addr
   //     一直没变过，`always @(*)` 自 time 0 之后再没被触发过，req_rdata 会
   //     停在 x（实测 iverilog 如此；把 req_addr 换成别的槽再换回来就好了，
   //     所以是个"偶发 x"）。连续赋值没有这个问题。改回 always @(*) 前请先
   //     想清楚这一点 —— devices/gpio_reg.v 的读 mux 正是 always @(*) 写法。
   //   ⚠ 读 COUNT 拿到的是**当前活值**：计数中每拍都在变，组合输出在进位
   //     那拍可能有毛刺。CPU 在 done 拍采一次是稳的；不要拿它当同步信号。
   //========================================================================
   assign req_rdata =
            (reg_idx == R_CTRL)   ? {{(data_digits-5){1'b0}}, ctrl} :
            (reg_idx == R_LOAD)   ? load :
            (reg_idx == R_COUNT)  ? count :
            (reg_idx == R_STATUS) ? {{(data_digits-1){1'b0}}, flag} :
                                    {data_digits{1'b0}};	// 未实现的槽：读 0

   assign req_ready = 1'b1;		// 单周期设备：随时可接单
   assign req_done  = req_valid;	// 与事务绑定（不要写成恒 1）

endmodule
