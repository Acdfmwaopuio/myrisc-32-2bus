//=============================================================================
// hsb_sdram_cfg.v —— sdram_32b **配置/状态寄存器口**的握手总线从机适配器
//
// 为什么单独一个端口，而不是塞进数据口的高位地址
// ---------------------------------------------------------------------------
//   * 数据口的地址是 23 位字节地址、整个窗口都要用；拿高位去编码寄存器等于
//     把窗口切碎，还要在数据口里做"这是寄存器还是内存"的分支。
//   * 本仓库已有先例：DMA 与 bus_ctrl_reg 就是同一片地址区里的两个端口
//     （north_bridge 的 d8 / d9）。两个端口 = 两个 MMIO 槽，译码交给北桥，
//     设备内部干净。
//
// 寄存器映射（偏移 = req_addr[4:2]，8 个槽只用 0..3）
// ---------------------------------------------------------------------------
//   +0x00 REF_PERIOD  RW   自动刷新周期（clk 拍），0 = 关掉自动刷新
//   +0x04 REF_FORCE   W1P  写 bit0=1 强制插一次刷新；读回恒 0
//   +0x08 STATUS      RO   [0]busy [1]init_done [2]refresh_pending
//                          [3]force_refresh [4]refresh_active [7:5]state
//   +0x0C REF_DONE    RO   累计自动刷新次数（32 位回绕）
//   +0x10..+0x1C      未实现：**读 0、写忽略**
//
//   ⚠ 未实现槽必须**严格译码**：只接 cfg_addr[1:0] 的话 0x10 会别名到 0x00，
//     "写 0x10 把刷新周期改掉"这种鬼故事就是松译码来的（devices/gpio_reg.v
//     的注释里记着同一个教训）。
//
// 时序（sdram_32b 的 cfg 读是**寄存输出、有 1 拍延迟**）
// ---------------------------------------------------------------------------
//   写：请求那一拍把 cfg_we/cfg_addr/cfg_wdata 摆出去（组合），控制器在这个沿
//       写进去 —— 所以写是 **1 拍** 完成。
//   读：请求那一拍把 cfg_addr 摆出去，控制器在这个沿把 cfg_rdata 更新成对应值
//       （下一拍有效）。适配器下一拍把它锁进 req_rdata，再下一拍给 done ——
//       所以读是 **2 拍** 完成。
//   两条都不违反"req_done=1 期间 req_rdata 稳定"。
//
//   `req_rdata` 用**寄存器**给出（不是把 cfg_rdata 直连出去）：sdram_32b 那边
//   特意把 cfg 读做成寄存输出就是为了不在"地址→译码→读数据→总线"上留一条跨
//   模块组合路径，本模块再直连出去就等于把它接回来了。
//=============================================================================
`timescale 1ns / 1ps

module hsb_sdram_cfg #(
    parameter data_digits = 32
)(
    input  wire                     clk,
    input  wire                     rst,

    // ---- 握手总线从机口 ----
    input  wire                     req_valid,
    input  wire                     req_we,
    input  wire [data_digits-1:0]   req_addr,
    input  wire [data_digits-1:0]   req_wdata,
    output reg  [data_digits-1:0]   req_rdata,
    output wire                     req_ready,
    output wire                     req_done,
    output wire [1:0]               status,

    // ---- sdram_32b 配置口 ----
    output wire                     cfg_we,
    output wire [1:0]               cfg_addr,
    output wire [31:0]              cfg_wdata,
    input  wire [31:0]              cfg_rdata
);

   localparam st_ready = 2'd0,
              st_wait  = 2'd1,   // 只在读时用：等 cfg_rdata 的寄存输出到位
              st_done  = 2'd2;

   wire [2:0] idx    = req_addr[4:2];      // 8 个槽
   wire       idx_hi = (idx > 3'd3);       // 未实现槽（0x10..0x1C）

   reg [1:0]              status_r;
   reg [1:0]              addr_r;          // 读：把地址保持到下一拍
   reg                    idx_hi_r;

   assign status  = status_r;
   assign req_done  = (status_r == st_done);
   assign req_ready = (status_r == st_ready);

   // cfg_addr：空闲拍直接引请求地址（好让控制器在这一拍就把读数据准备好），
   // 非空闲拍用锁存值保持住。
   assign cfg_addr  = (status_r == st_ready) ? idx[1:0] : addr_r;
   assign cfg_wdata = req_wdata;
   // 写脉冲：组合、单拍、只在真正命中的槽上。未实现槽写忽略。
   assign cfg_we    = (status_r == st_ready) && req_valid && req_we && !idx_hi;

   always @(posedge clk)
     if (rst) begin
        status_r  <= st_ready;
        addr_r    <= 2'd0;
        idx_hi_r  <= 1'b0;
        req_rdata <= {data_digits{1'b0}};
     end else
       case (status_r)
          st_ready:
            if (req_valid) begin
               addr_r   <= idx[1:0];
               idx_hi_r <= idx_hi;
               if (req_we) status_r <= st_done;        // 写：1 拍
               else        status_r <= st_wait;        // 读：还要等寄存输出
            end

          st_wait: begin
             // 读：cfg_rdata 此刻已经是 addr_r 对应的值（控制器上一沿更新的）
             req_rdata <= idx_hi_r ? {data_digits{1'b0}} : cfg_rdata;
             status_r  <= st_done;
          end

          st_done:
            if (!req_valid) status_r <= st_ready;

          default: status_r <= st_ready;
       endcase

endmodule
