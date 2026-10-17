//=============================================================================
// sdram_32b.v -- 32 位逻辑侧的 SDRAM 控制器（Tang Nano 20K 片上 64Mbit SDRAM）
//
// 来源与改动
// ---------------------------------------------------------------------------
// 从 nand2mario 的 sdram.v（/home/user/srcs/fpga-learn/sey/src/sdram.v，
// 即 NESTang 用的那份）扩展而来。**颗粒侧接口、状态机骨架、全部 T_xx/CAS
// 参数一行未改**，改动只有三处：
//
//   (1) 逻辑侧数据通路 8 位 -> 32 位
//   (2) 自动刷新从"外部喂 refresh 脉冲"改成"控制器内部按寄存器周期自己刷"
//   (3) 命令编码收进 sdram_cmd() task（**纯可读性重构，时序/拍数不变**）
//
// (1) 数据通路
//   8 位原版                                 本版（32 位）
//   ---------------------------------------  ---------------------------------
//   din[7:0] / dout[7:0]                     din[31:0] / dout[31:0]
//   靠 addr[1:0] 选字节（off + next_dout）    去掉；字对齐，一次搬 4 字节
//   写：din 复制 4 份，DQM 只打开 1 个字节    写：din_be[3:0] -> DQM = ~din_be
//   读：DQM=0 读整字，再由 off 挑 1 个字节    读：DQM=0，直接给整字
//   dout32（直接引 DQ，未寄存）               合并进 dout，不再单独引出
//
//   颗粒的 DQ 本来就是 32 位，一次事务物理上就搬了 4 字节。原版把逻辑侧切成
//   字节用，于是 SoC 上一个 32 位 `lw` 要发 4 次事务 = 20 拍；本版 1 次 = 5 拍。
//   带宽 5.4 MB/s -> 21.6 MB/s（27MHz、5 拍/次）。
//
// (2) 内部自动刷新
//   原版把刷新交给调用方（"4096 次 / 64ms，所以每 15us 喂一次"），而 busy 期间
//   拉 refresh 会被**静默忽略** —— 调用方拿不到任何反馈，症状是"跑一会儿才错"。
//   本版把计时器和仲裁都收进控制器：
//     * 周期由 REF_PERIOD 寄存器配置（复位默认见 REF_PERIOD_DEFAULT）
//     * 到点置 refresh_pending，控制器在**下一个 IDLE 拍**优先把它发出去
//     * 也可通过 REF_FORCE 寄存器强制插一次
//   于是"刷新会不会被业务流量饿死"不再依赖调用方写对。
//
// (3) 命令编码收进 task
//   原来九处 `{SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_*;` 现在都是
//   `sdram_cmd(CMD_*)`。**纯可读性重构**：还是非阻塞赋值、还是"开头默认 NOP、
//   case 里覆盖"，时序和拍数与重构前逐字等价（task 上面的注释写了为什么）。
//
//=============================================================================
// 对外契约（集成时按这个来，比原版更严格一点）
//=============================================================================
//   * **只有 `accepting == 1` 的那一拍才能发 `rd`/`wr`**。
//     刷新到期时 `accepting` 会变低（此时控制器会把刷新发出去），
//     所以"刷新绝不饿死"和"外部命令绝不丢失"这两件事同时成立。
//     ⚠ 不遵守这条就会丢命令 —— 原版没有这个门，调用方只能靠猜，这正是
//       本项目实测丢过 335 次写的原因（见 README）。
//   * `rd`/`wr` 是**脉冲**（一拍），`addr`/`din`/`din_be` 必须同拍有效。
//     命令被受理后立刻开始，没有等待队列。
//   * 读：命令受理后第 4 拍 `data_ready` 拉高一拍，**就在那一拍** `dout` 有效
//     （`dout` 是组合输出 = data_ready ? DQ : 上一次锁存值）
//   * 写：没有"写完成"脉冲，靠 `busy` 落下判断
//   * 一次事务（读/写/刷新）都是 5 拍完成，零流水、零重叠
//   * 每次访问都带 auto-precharge，**行缓冲不复用**（连读同一行也要重新 ACT）
//   * `addr` 是 23 位**字节**地址，但 bit[1:0] 被忽略（必须字对齐）
//   * `din_be[3:0]`：1 = 该字节参与本次写（be[0] 对应 DQ[7:0]）。
//     be=4'b0000 是一次"什么都不写的写"，仍然占 5 拍
//   * 需要 180° 相移的 clk_sdram（PLL 的 clkoutp）驱动 SDRAM_CLK
//
//=============================================================================
// 配置 / 状态寄存器（同 clk 域，单拍写、组合读）
//=============================================================================
//   0x0 REF_PERIOD  RW   自动刷新周期，单位 = clk 拍。0 = 关掉自动刷新。
//                        复位默认 = REF_PERIOD_DEFAULT
//   0x1 REF_FORCE   W1P  写 bit0=1 -> 尽快插一次刷新（被服务后自清）；读回恒 0
//   0x2 STATUS      RO   [0] busy  [1] init_done  [2] refresh_pending
//                        [3] force_refresh  [4] refresh_active  [7:5] state
//   0x3 REF_DONE    RO   累计完成的自动刷新次数（32 位回绕）
//
//   ⚠ 写是单拍同步写；**读是寄存输出、有 1 拍延迟**（理由见下面"配置/状态寄存器"）。
//     调用方：把 cfg_addr 摆好、保持至少 1 拍，下一拍再取 cfg_rdata。
//
//   ⚠ REF_PERIOD 是**拍数**，不是微秒。换算：
//       15.625us（tREFI，4096 次 / 64ms）@27MHz = 421.9 拍
//       默认 384 拍 ≈ 14.2us，留了约 9% 余量。
//     换主频 / 换颗粒时必须重算这个默认值。
//=============================================================================

module sdram_32b
#(
    parameter         FREQ = 27_000_000, // 只用于上电 200us 计数
    parameter         DATA_WIDTH = 32,
    parameter         ROW_WIDTH = 11,    // 2K rows
    parameter         COL_WIDTH = 8,     // 256 words(32bit) per row = 1KB
    parameter         BANK_WIDTH = 2,    // 4 banks

    // 时间参数：沿用原版为 <=66.7MHz 设的值（单位 = clk 拍）
    parameter [3:0]   CAS  = 4'd2,       // 2/3 拍，写进 mode register
    parameter [3:0]   T_WR = 4'd2,       // 写恢复
    parameter [3:0]   T_MRD= 4'd2,       // mode register set
    parameter [3:0]   T_RP = 4'd1,       // precharge -> active
    parameter [3:0]   T_RCD= 4'd1,       // active -> r/w
    parameter [3:0]   T_RC = 4'd4,       // ref/active -> ref/active

    // 自动刷新周期的复位默认值（clk 拍）。384 @27MHz ≈ 14.2us < 15.625us(tREFI)。
    // 上电即可用，之后可由 cfg 口改写。
    parameter [31:0]  REF_PERIOD_DEFAULT = 32'd384
)
(
    // ---- 颗粒侧 ----
    inout  [DATA_WIDTH-1:0]      SDRAM_DQ,
    output reg [ROW_WIDTH-1:0]   SDRAM_A,
    output reg [BANK_WIDTH-1:0]  SDRAM_BA,
    output                       SDRAM_nCS,   // 常 0
    output reg                   SDRAM_nWE,
    output reg                   SDRAM_nRAS,
    output reg                   SDRAM_nCAS,
    output                       SDRAM_CLK,
    output                       SDRAM_CKE,   // 常 1
    output reg [3:0]             SDRAM_DQM,

    // ---- 逻辑侧（32 位）----
    input                        clk,
    input                        clk_sdram,  // clk 的 180° 相移（PLL clkoutp）
    input                        resetn,
    input                        rd,         // 命令：读（脉冲，仅 accepting=1 时有效）
    input                        wr,         // 命令：写（脉冲，仅 accepting=1 时有效）
    input      [22:0]            addr,       // 字节地址，bit[1:0] 忽略
    input      [31:0]            din,        // 写数据
    input      [3:0]             din_be,     // 写字节使能，1 = 该字节参与
    output     [31:0]            dout,       // data_ready 那一拍有效
    output reg                   data_ready,
    output reg                   busy,       // 1 = 正忙（事务或刷新）
    output                       accepting,  // ⚠ 只有这一拍为 1 才能发 rd/wr

    // ---- 配置 / 状态寄存器 ----
    input                        cfg_we,     // 单拍写脉冲
    input      [1:0]             cfg_addr,   // 字地址
    input      [31:0]            cfg_wdata,
    output reg [31:0]            cfg_rdata    // 组合读
);

//=============================================================================
// DQ 三态与读写数据通路
//=============================================================================
reg                   dq_oen;       // 0 = 输出（驱动 DQ）
reg  [DATA_WIDTH-1:0] dq_out;
assign SDRAM_DQ = dq_oen ? {DATA_WIDTH{1'bz}} : dq_out;
wire [DATA_WIDTH-1:0] dq_in = SDRAM_DQ;

// 读数据：data_ready 那一拍直接把 DQ 送出去；其余时间给上一次锁存的值
// （与原版 `dout = data_ready ? next_dout : dout_buf` 同一契约，只是 32 位）
reg  [DATA_WIDTH-1:0] dout_buf;
assign dout = data_ready ? dq_in : dout_buf;

assign SDRAM_CLK = clk_sdram;
assign SDRAM_CKE = 1'b1;
assign SDRAM_nCS = 1'b0;

//=============================================================================
// 状态编码与颗粒命令（与 `{nRAS, nCAS, nWE}` 真值表一一对应）
//=============================================================================
reg [2:0] state;
localparam INIT    = 3'd0;
localparam CONFIG  = 3'd1;
localparam IDLE    = 3'd2;
localparam READ    = 3'd3;
localparam WRITE   = 3'd4;
localparam REFRESH = 3'd5;

localparam CMD_SetModeReg   = 3'b000;
localparam CMD_AutoRefresh  = 3'b001;
localparam CMD_PreCharge    = 3'b010;
localparam CMD_BankActivate = 3'b011;
localparam CMD_Write        = 3'b100;
localparam CMD_Read         = 3'b101;
localparam CMD_NOP          = 3'b111;

// 突发长度固定 1：DQ 是 32 位，一次事务 = 一个 32 位字 = 4 字节
localparam [2:0]  BURST_LEN = 3'b0;
localparam        BURST_MODE = 1'b0;
localparam [10:0] MODE_REG = {4'b0, CAS[2:0], BURST_MODE, BURST_LEN};

//=============================================================================
// 命令编码：{nRAS, nCAS, nWE} 这三根线合起来就是 SDRAM 的命令真值表
//
// 为什么收成一个 task
// ------------------
//   状态机里原来一行一条 `{SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_*;` 写了
//   九遍 —— 每行都在重复"这三根线是一组命令"这件事，而且命令一多就容易在某个
//   分支里只拉两根线。收进 task 之后，状态机里读到的是"发什么命令"，不是
//   "哪三根线怎么拉"。
//
//   时序、拍数、优先级**一个字没变**：
//     * 还是非阻塞赋值（`<=`），和原来逐字等价；
//     * 每个 always 块开头先发 CMD_NOP、case 里再覆盖 —— 同一 always 块里
//       后写的非阻塞赋值优先，与原版"默认 NOP + 各分支覆盖"的写法一致。
//=============================================================================
task sdram_cmd;
    input [2:0] cmd;
    begin
        {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= cmd;
    end
endtask

reg cfg_now;              // 上电 200us 后的配置脉冲
reg [3:0] cycle;          // 一次操作内部的拍计数
reg [22:0] addr_buf;

// ---- 命令现场（在 IDLE 那一拍锁存，与命令一并生效）----
reg [DATA_WIDTH-1:0] din_buf;
reg [3:0]            dqm_buf;   // = ~din_be，DQM 是**高有效屏蔽**

//=============================================================================
// 内部自动刷新：计时器 + 仲裁
//
//   ref_cnt 数到 ref_period 就把 refresh_pending 置起并停表；控制器在下一个
//   IDLE 拍优先把它发出去（refresh_issued），然后 pending/计数器一起清零。
//   ref_period = 0 时整个自动刷新关掉（REF_FORCE 仍然可用）。
//=============================================================================
reg  [31:0] ref_period;
reg  [31:0] ref_cnt;
reg         refresh_pending;
reg         force_refresh;
reg         refresh_issued;     // 本拍正在把刷新发出去（单拍）
reg  [31:0] ref_done;           // 累计完成的刷新次数

wire init_done      = (state != INIT) && (state != CONFIG);
wire refresh_req    = refresh_pending | force_refresh;
wire refresh_active = (state == REFRESH);

// 调用方只有在这一拍才能发 rd/wr
assign accepting = (state == IDLE) && !refresh_req;

//=============================================================================
// 主状态机（结构、拍数、时序全部照原版；只多了 IDLE 里的刷新分支）
//=============================================================================
always @(posedge clk) begin
    cycle <= cycle == 4'd15 ? 4'd15 : cycle + 4'd1;
    // 默认回 NOP（case 里要发真命令时再覆盖一次）
    sdram_cmd(CMD_NOP);

    refresh_issued <= 1'b0;

    casex ({state, cycle})
        //------------------------------------------------------------------------
        // 上电后等 200us，再走配置序列
        //------------------------------------------------------------------------
        {INIT, 4'bxxxx}: if (cfg_now) begin
            state <= CONFIG;
            cycle <= 0;
        end

        //  cycle  / 0 \___/ 1 \___/ 2 \___/ ... __/ 6 \___/ ...___/10 \___/11 \___
        //  cmd            |PC_All |Refresh|       |Refresh|       |  MRD  |       | _next_
        //                 '-T_RP--`----  T_RC  ---'----  T_RC  ---'------T_MRD----'
        {CONFIG, 4'd0}: begin
            sdram_cmd(CMD_PreCharge);
            SDRAM_A[10] <= 1'b1;                    // all banks
        end
        {CONFIG, T_RP}: begin
            sdram_cmd(CMD_AutoRefresh);
        end
        {CONFIG, T_RP+T_RC}: begin
            sdram_cmd(CMD_AutoRefresh);
        end
        {CONFIG, T_RP+T_RC+T_RC}: begin
            sdram_cmd(CMD_SetModeReg);
            SDRAM_A[10:0] <= MODE_REG;
        end
        {CONFIG, T_RP+T_RC+T_RC+T_MRD}: begin
            state <= IDLE;
            busy  <= 1'b0;                          // 配置完成
        end

        //------------------------------------------------------------------------
        // 收命令：**刷新优先**，然后是外部的读/写
        //
        // 刷新优先在这里是安全的：refresh_req 期间 accepting=0，调用方不会在
        // 这一拍发命令，所以"优先"挤不掉任何外部命令。
        //------------------------------------------------------------------------
        {IDLE, 4'bxxxx}: begin
            if (refresh_req) begin
                // 每次读写都带 auto-precharge，所以刷新前不需要 precharge-all
                sdram_cmd(CMD_AutoRefresh);
                state          <= REFRESH;
                cycle          <= 4'd1;
                busy           <= 1'b1;
                refresh_issued <= 1'b1;
            end else if (rd | wr) begin
                sdram_cmd(CMD_BankActivate);
                SDRAM_BA <= addr[ROW_WIDTH+COL_WIDTH+BANK_WIDTH-1+2 : ROW_WIDTH+COL_WIDTH+2];
                SDRAM_A  <= addr[ROW_WIDTH+COL_WIDTH-1+2 : COL_WIDTH+2];
                state    <= rd ? READ : WRITE;
                addr_buf <= addr;
                if (wr) begin
                    din_buf <= din;
                    dqm_buf <= ~din_be;                 // 只在写的时候用得上
                end
                cycle <= 4'd1;
                busy  <= 1'b1;
            end
        end

        //------------------------------------------------------------------------
        // 读：cycle  / 0 \_/ 1 \_/ 2 \_/ 3 \_/ 4 \_/ 5 \_
        //     cmd         |Act | Read| NOP | NOP | _next_
        //     DQ                          | Dout(32b) |
        //------------------------------------------------------------------------
        {READ, T_RCD}: begin
            sdram_cmd(CMD_Read);
            SDRAM_A[10]   <= 1'b1;                              // auto precharge
            SDRAM_A[9:0]  <= {1'b0, addr_buf[COL_WIDTH-1+2:2]};  // 列（按字编址）
            SDRAM_DQM     <= 4'b0;                              // 读的时候读整字
        end
        {READ, T_RCD+CAS}: begin
            data_ready <= 1'b1;                                 // 组合 dout = dq_in
        end
        {READ, T_RCD+CAS+4'd1}: begin
            data_ready <= 1'b0;
            dout_buf   <= dq_in;                                // 锁存给后续读
            busy       <= 1'b0;
            state      <= IDLE;
        end

        //------------------------------------------------------------------------
        // 写：cycle / 0 \_/ 1 \_/ 2 \_/ 3 \_/ 4 \_/ 5 \_
        //     cmd        |Act |Write| NOP | NOP | _next_
        //     DQ                | Din(32b)  |
        //------------------------------------------------------------------------
        {WRITE, T_RCD}: begin
            sdram_cmd(CMD_Write);
            SDRAM_A[10]   <= 1'b1;                              // auto precharge
            SDRAM_A[9:0]  <= {1'b0, addr_buf[COL_WIDTH-1+2:2]};
            SDRAM_DQM     <= dqm_buf;                           // 按字节使能屏蔽
            dq_out        <= din_buf;                           // 整字送上 DQ
            dq_oen        <= 1'b0;                              // DQ 输出打开
        end
        {WRITE, T_RCD+4'd1}: begin
            dq_oen <= 1'b1;                                     // 释放 DQ
        end
        {WRITE, T_RCD+T_WR+T_RP}: begin
            busy  <= 1'b0;
            state <= IDLE;
        end

        //------------------------------------------------------------------------
        // 刷新：cycle / 0 \_/ 1 \_/ 2 \_/ 3 \_/ 4 \_/ 5 \_
        //------------------------------------------------------------------------
        {REFRESH, T_RC}: begin
            state <= IDLE;
            busy  <= 1'b0;
        end
    endcase

    if (~resetn) begin
        busy      <= 1'b1;
        dq_oen    <= 1'b1;      // 关掉 DQ 输出
        SDRAM_DQM <= 4'b0;
        state     <= INIT;
    end
end

//=============================================================================
// 刷新计时器 / pending / 计数
//=============================================================================
always @(posedge clk) begin
    if (!resetn) begin
        ref_cnt         <= 32'd0;
        refresh_pending <= 1'b0;
    end else if (!init_done || ref_period == 32'd0) begin
        // 还没配置完，或自动刷新被关掉：表清零，不产生事件
        ref_cnt         <= 32'd0;
        refresh_pending <= 1'b0;
    end else if (refresh_issued) begin
        ref_cnt         <= 32'd0;
        refresh_pending <= 1'b0;
    end else if (refresh_pending) begin
        // 已经到点，停表等它被服务（此时 accepting=0，外部发不进命令）
    end else if (ref_cnt >= ref_period - 32'd1) begin
        ref_cnt         <= 32'd0;
        refresh_pending <= 1'b1;
    end else begin
        ref_cnt <= ref_cnt + 32'd1;
    end
end

always @(posedge clk) begin
    if (!resetn)             ref_done <= 32'd0;
    else if (refresh_issued) ref_done <= ref_done + 32'd1;
end

//=============================================================================
// 配置 / 状态寄存器
//
// 读数据是**寄存输出**，不是组合 mux 直通。
//   理由：`cfg_addr` 是从总线/适配器过来的，若把 case 的组合结果直接送到模块外，
//   就等于给"地址 -> 译码 -> 读数据 -> 总线"接了一条跨模块的长组合路径，
//   会顶到 fmax。寄存一拍把这个路径截断在模块内部。
//   代价：**读有 1 拍延迟** —— `cfg_addr` 必须保持至少 1 拍，随后 `cfg_rdata`
//   才是它对应的值。调用方按"下一个时钟周期取数"来写即可。
//=============================================================================
always @(posedge clk) begin
    if (!resetn) begin
        ref_period    <= REF_PERIOD_DEFAULT;
        force_refresh <= 1'b0;
    end else begin
        // REF_FORCE 是写 1 脉冲（W1P）：被服务后自清
        if (refresh_issued) force_refresh <= 1'b0;

        if (cfg_we) begin
            case (cfg_addr)
                2'd0:    ref_period <= cfg_wdata;
                2'd1:    if (cfg_wdata[0]) force_refresh <= 1'b1;
                default: ;   // 0x2 / 0x3 只读
            endcase
        end
    end
end

always @(posedge clk) begin
    if (!resetn) begin
        cfg_rdata <= 32'h0;
    end else begin
        case (cfg_addr)
            2'd0:    cfg_rdata <= ref_period;
            2'd1:    cfg_rdata <= 32'h0;            // REF_FORCE 读回恒 0
            2'd2:    cfg_rdata <= {24'b0, state, refresh_active, force_refresh,
                                   refresh_pending, init_done, busy};
            2'd3:    cfg_rdata <= ref_done;
            default: cfg_rdata <= 32'h0;
        endcase
    end
end

//=============================================================================
// 上电 200us 延时 -> cfg_now 单拍脉冲
//
// ⚠ 原版这里写的是 FREQ/1000*200/1000。换算下来确实是 200us 的拍数，但式子的
//   量纲是乱的（FREQ/1000 是 kHz，*200 再 /1000 又除回去了，纯属凑对）。
//   本版写成 FREQ/1_000_000*200（= us 数），27MHz -> 5400 拍，与原来一致。
//=============================================================================
localparam [30:0] POWERUP_CYCLES = FREQ / 1_000_000 * 200;   // 27MHz -> 5400

reg [30:0] rst_cnt;
reg        rst_done, rst_done_p1;

always @(posedge clk) begin
    rst_done_p1 <= rst_done;
    cfg_now     <= rst_done & ~rst_done_p1;   // 上升沿检测

    if (rst_cnt != POWERUP_CYCLES) begin
        rst_cnt  <= rst_cnt + 31'd1;
        rst_done <= 1'b0;
    end else begin
        rst_done <= 1'b1;
    end

    if (~resetn) begin
        rst_cnt  <= 31'd0;
        rst_done <= 1'b0;
    end
end

endmodule
