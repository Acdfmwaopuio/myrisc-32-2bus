# 接入 SDRAM：地址分配与集成清单

> 状态：**已接进 SoC 并在仿真里验完**（2026-10-17）；**还没上板**。
> 设备契约、实测数据、6 个负例见 [`devices/sdram/README.md`](../devices/sdram/README.md)。
>
> 已落地（时钟走 §5 的**方案 A**：`clk_sdram = ~clk`，不引 PLL）：
> 北桥设备 11/12 + 译码 + `own_eff` + `OWN_WR_MASK`；`soc_v2` 例化 `sdram_dev`
> 并引出 55 根颗粒脚；顶层透传；`dbg.cst` 贴了 55 行 SIP 键合脚；两份源文件清单。
>
> 仿真证据（都是本轮实测）：
> | 跑什么 | 结果 |
> |---|---|
> | `make sdram_tb`（设备级正例） | PASS |
> | `bash devices/sdram/run.sh all`（正例 + 6 负例） | 正例 PASS，nc1..nc6 全 FAIL（符合预期） |
> | `bash test-instr/autotest/run_sdram.sh`（**CPU 级端到端**） | 28 PASS / 0 FAIL |
> | `bash test-instr/autotest/run_owner.sh`（所有权 44 项） | 44 PASS / 0 FAIL |
> | `bash test-instr/autotest/run_mem.sh`（内存译码 5 项） | 5/5 PASS |
> | `make -C tops/dbg check`（板级 elaborate） | elaborate OK |
>
> **只差上板**：综合/布线/烧写要人自己跑（见 §9），重点看 nextpnr 报告里
> `~clk` 驱动 IO 的那根脚与资源占用。

## 0. 改动了哪些文件（2026-10-17 已落地；时钟走 §5 方案 A）

| 文件 | 改什么 |
|---|---|
| `rtl-design/north_bridge_v2.v` | `N_DEV` 11→13、加两个设备号、译码两条积项、`own_eff`、8 条拼接、`decide_resp` 两个分支、`enc_dev` |
| `rtl-design/bus_ctrl_reg.v` | `OWN_WR_MASK` 加 bit11（1 行） |
| `rtl-design/soc_v2.v` | 加 55 个颗粒引脚 + 2 个设备口的线 + 例化 `sdram_dev` |
| `tops/dbg/pico_dbg_top.v` | 透传 55 根颗粒脚；`clk_sdram` 取 `~clk` 或 PLL（**§5 选**） |
| ~~`tops/dbg/gowin_rpll.v`~~（**没动**：走方案 A，不需要 PLL） | — |
| ~~`rtl-design/sim_cells.v`~~（**没动**：同上） | — |
| `tops/dbg/dbg.cst` | 贴参考工程那 55 行 SIP 键合脚 |
| `Makefile` | `rtl_srcs` 加 `devices/sdram/` 那 5 个 .v（`sdr_model.v` **不要**加） |
| `test-instr/autotest/rtl_srcs.sh` | 同上（CPU 级仿真的那份清单） |
| `test-instr/autotest/sdram.{asm,tb.v,run_sdram.sh}`（新） | **CPU 级端到端**测试（见上面证据表） |
| `test-instr/autotest/owner_tb.v` | 掩码期望 0x00DE→0x08DE + 设备 11/12 的归属用例 |

---

## 1. 地址分配（已定，与 `doc/dma-design.md` §3/§5.1 同步）

| 地址范围 | 内容 | 大小 | 设备口 | 归属 |
|---|---|---|---|---|
| `0x0000_0000 - 0x0000_3FFF` | block0（bootcode + 全局量 + 栈） | 16K | d0 | 恒 CPU |
| `0x0000_4000 - 0x0000_BFFF` | data1-4（各 8K，2026-10-17 由 4K 加深） | 32K | d1-d4 | `own[1..4]` |
| `0x0000_C000 - 0x007F_FFFF` | **未分配**（空洞，走 nodev） | ~8MB | — | — |
| **`0x0080_0000 - 0x00FF_FFFF`** | **SDRAM 线性窗口** | **8MB** | **d11** | **`own[11]`（可归 DMA）** |
| `0x0100_0000 - 0xFFFF_7FFF` | 未分配（空洞） | — | — | — |
| `0xFFFF_8000 - 0xFFFF_FFFF` | MMIO（32 槽 × 1KB） | 32K | — | — |
| **`0xFFFF_E800`** | **SDRAM 配置口**（槽 26） | 1K | **d12** | **恒 CPU**（`own` 硬连 0） |

已占的 MMIO 槽：27 timer / 28 intr_ctrl / 29 usart1 / 30 gpio / 31 dma+bus_ctrl_reg
（`north_bridge_v2.v` 的 `MS_*`）。**0..26 空着**，取 **26** 就紧贴现有那一簇。

### 为什么是 `0x0080_0000`

1. **窗口层吃 `addr[22:0]`**（窗口必须按自身大小对齐，`ram_win_adapter` 同一套约定），
   8MB 窗口 ⇒ 基址必须是 `0x0080_0000` 的整数倍。`0x0080_0000` 是**唯一**一个既不撞
   block0/data1-4（现在到 `0xBFFF`）、也不撞 MMIO 的 8MB 对齐基址。
2. 译码只要**一条比较**：`a[31:23] == 9'h001`，而且与现有三段**天然互斥**：
   - 低 32K 要 `a[31:14] == 0` 或 `1`，data3/4 要 `== 2`（此时 `a[31:23] == 0`）
   - MMIO 要 `a[31:15] == 17'h1_FFFF`
   - 本段 `a[31:23] == 1`
   三者不可能同拍成立 ⇒ **保住 `decode_addr` 的 one-hot**，可以继续并行译码
   （`north_bridge_v2.v:275-291` 那条优化）。⚠ 这条 **autotest 和 `make check` 都盖不到**
   （见该文件 466-469 行），改的时候必须自己确认是**积项**、不能塞进 if-else 链。
3. 为什么不是紧挨 RAM 的 `0x0000_8000`：它不是 8MB 对齐（除非给窗口层加一个基址减法器，
   那是另一轮改动）。空洞留着无害，走 nodev 会拿到 `rdata=0 + done`（§7.3 的错误事务），
   而且 `h0_nodev` 会让调试器/软件能区分"没这个地址"。

### ⚠ ISA 后果：SDRAM **够不到"一条指令"**

`r0` + 16 位符号立即数只能直连 `0x0000_0000-0x0000_7FFF` 与 `0xFFFF_8000-0xFFFF_FFFF`
（`doc/dma-design.md` §3.1）。8MB 窗口**不可能**塞进这 64K，所以：

- 任何 SDRAM 访问都要先有一条基址指令（`lui` 或一条常驻的基址寄存器）。
  这不是这次分配选错了地址 —— 换任何 8MB 对齐基址都一样。
- 建议在 ABI 里**留一个寄存器当 SDRAM 基址**（形如 `$sdram = 0x0080_0000`），
  那么 `lw/sw off($sdram)` 一条指令够到 ±32K；跨 64K 边界时软件自己调基址。
  具体留哪个寄存器、要不要进 `doc/light-abi-design.md` 的寄存器分组，由你定。
- 编译器不管这件事也能跑：`*(volatile int *)0x00800000 = x;` 会展开成 `lui + sw` ✓
  （qbe 的 `Oaddr` 路径本来就支持任意 32 位绝对地址）。

### 要把这两行并进 `doc/dma-design.md`

- §3.1 的表加一行 SDRAM 窗口；
- §5.1 的设备表加 d11/d12，并在 §4.2 的 OWN 表里加 `[11] SDRAM 数据口 ✅ / [12] SDRAM 配置口 ❌`。

### 为什么数据口和配置口是**两个**设备口

因为**归属不同**，不能合：

- 数据口要能归 DMA（块搬运是 SDRAM 存在的主要理由）⇒ `own[11]` **可写**；
- 配置口能动 `REF_PERIOD` / 强制刷新 ⇒ 必须**恒 CPU**。

这正是 dma_ctrl / bus_ctrl_reg 先例的做法（同一个 MMIO 槽号 31，靠 `a[5]` 分成两个设备口，
两个 own 位都硬连 0）。合成一个口的话，`own[11]=1` 会顺手把"改刷新周期"的权力交给 DMA ——
那和"定时器恒 CPU"的理由（`north_bridge_v2.v:333-336`）是同一类越权。

---

## 2. `rtl-design/north_bridge_v2.v`（8 处，缺一处就会静默错位）

```verilog
// (1) 端口列表：加两组（数据口 d11 + 配置口 d12），信号名/顺序照 d10 那组
    output wire                  d11_ready, d11_done,
    output wire [data_digits-1:0] d11_rdata,
    ...
    input  wire                  d11_valid, d11_we,
    input  wire [data_bytes-1:0]  d11_byte_en,
    input  wire [data_digits-1:0] d11_addr, d11_wdata,
   （d12_* 同样一组）

// (2) 设备数 + 设备号
    localparam N_DEV = 13;
    localparam [3:0] ... D_TIMER = 4'd10, D_SDRAM = 4'd11, D_SDRAMC = 4'd12;

// (3) 译码：**两条积项**，写在 MMIO 那一组旁边
    localparam [4:0] ... MS_SDRAM = 5'd26;      // 0xFFFF_E800
    ...
    // SDRAM 线性窗口 @0x0080_0000-0x00FF_FFFF（8MB，8MB 对齐）
    //   ⚠ 与低 32K / MMIO 三段天然互斥，one-hot 不受影响（见 §1 理由 2）
    sel[D_SDRAM]  = (a[31:23] == 9'h001);
    // SDRAM 配置口：MMIO 槽 26（a[14:10]）
    sel[D_SDRAMC] = (a[31:15] == 17'h1_FFFF) && (a[14:10] == MS_SDRAM);

// (4) own_eff：13 位。bit12 硬连 0（配置口恒 CPU）、bit11 取 own[11]
    wire [N_DEV-1:0] own_eff = {1'b0, own[11], 1'b0, 1'b0, 1'b0, own[7], own[6],
                                1'b0, own[4], own[3], own[2], own[1], 1'b0};

// (5) 8 条拼接（valid/we/byte_en/addr/wdata + rdata/ready/done）：每条的 {} 里
//     各加一个 d11_* / d12_* 项，顺序仍 12→0，与端口声明一致

// (6) decide_resp 的 (* parallel_case *) case 里加两行（必须是**常量** sel 下标）
              sel[11]: resp_at(4'd11, d_ready, d_done, d_rdata, ry, dn, rd);
              sel[12]: resp_at(4'd12, d_ready, d_done, d_rdata, ry, dn, rd);

// (7) enc_dev：11 = 4'b1011、12 = 4'b1100，所以
         enc_dev[0] = v[1]|v[3]|v[5]|v[7]|v[9]|v[11];
         enc_dev[1] = v[2]|v[3]|v[6]|v[7]|v[10]|v[11];
         enc_dev[2] = v[4]|v[5]|v[6]|v[7]|v[12];
         enc_dev[3] = v[8]|v[9]|v[10]|v[11]|v[12];
```

`resp_at` 的 `idx` 本来就是 4 位（0..15），13 个设备不用改宽度 ✓。
多两个设备口 = `own_lat` 多 2 个 FF + 少量 mux，资源可忽略。

## 3. `rtl-design/bus_ctrl_reg.v`（1 行）

```verilog
// 让 DMA 能把 SDRAM 数据口拿走；bit12（配置口）**故意不在掩码里** ——
// 与 0/5/8/9/10 一样靠"掩码 + 北桥 own_eff 硬连 0"双保险。
localparam [15:0] OWN_WR_MASK = 16'b0000_1000_1101_1110;   // 0x08DE（原 0x00DE）
```

## 4. `rtl-design/soc_v2.v`

```verilog
// (a) 端口：55 根颗粒脚 + 时钟。**名字照参考工程**，这样 cst 可以整段照贴：
//       O_sdram_clk, O_sdram_cke, O_sdram_cs_n, O_sdram_cas_n, O_sdram_ras_n,
//       O_sdram_wen_n, IO_sdram_dq[31:0], O_sdram_addr[10:0], O_sdram_ba[1:0],
//       O_sdram_dqm[3:0]（+ 输入 clk_sdram）

// (b) 例化（放在 gpio_dev 那片设备旁边）
   sdram_dev #(.FREQ(27_000_000)) sdram (
      .clk(clk), .clk_sdram(clk_sdram), .rst(rst),
      .d_valid(sd_valid), .d_we(sd_we), .d_addr(sd_addr), .d_wdata(sd_wdata),
      .d_byte_en(sd_byte_en), .d_rdata(sd_rdata), .d_ready(sd_ready),
      .d_done(sd_done), .d_status(),
      .c_valid(sdc_valid), .c_we(sdc_we), .c_addr(sdc_addr), .c_wdata(sdc_wdata),
      .c_rdata(sdc_rdata), .c_ready(sdc_ready), .c_done(sdc_done), .c_status(),
      .SDRAM_DQ(IO_sdram_dq), .SDRAM_A(O_sdram_addr), .SDRAM_BA(O_sdram_ba),
      .SDRAM_nCS(O_sdram_cs_n), .SDRAM_nWE(O_sdram_wen_n),
      .SDRAM_nRAS(O_sdram_ras_n), .SDRAM_nCAS(O_sdram_cas_n),
      .SDRAM_CLK(O_sdram_clk), .SDRAM_CKE(O_sdram_cke), .SDRAM_DQM(O_sdram_dqm),
      .sdram_accepting(), .sdram_busy());

// (c) 北桥那边接 d11_* = sd_* / d12_* = sdc_*（照 d10 那段写）
```

- 配置口的 `c_addr` **给全地址就行**（设备只看 `[4:2]`；不像 intr_ctrl 那样要减基址）。
- `FREQ` 必须等于**实际 clk 频率**（它只用来算上电 200 µs 的拍数：27MHz→5400 拍）。
  哪天真改了主频（`CLK_DIV2`），这里和 `REF_PERIOD` 默认值都要跟着重算。

## 5. 时钟：要的是**相移**，不是 PLL（`SDRAM_CLK = ~clk` 就够）

颗粒在 `SDRAM_CLK` 上升沿采样。要求只有一条：**采样那一沿要落在 FPGA 输出的命令/DQ 窗口里**。

### 5.1 为什么"同相直连"不行（不是"有风险"，是基本必错）

`SDRAM_CLK = clk`（同相）时两条路的起点是同一个全局时钟沿：

| 路径 | 组成 |
|---|---|
| 时钟到脚 | 全局时钟网 → IO 缓冲 → 走线（**路上没有触发器**） |
| 数据到脚 | FF `Tco`(1.5~2.5ns) → 布线 → IO 缓冲 → 走线（**多一级触发器**） |

数据比时钟沿晚约 **2~4ns**，而颗粒的建立时间 ~1.5ns ⇒ 颗粒采到的是**上一拍**的值。
后果不是"偶尔错"：命令整体晚一拍 ⇒ READ 的数据落在控制器采样窗口**之外**（`data_ready`
那一拍读到的是 Hi-Z / 上次的值）、写进去的是上一拍的 DQ。而且**它会不会"看起来能跑"
取决于布局**（时钟脚离触发器多远）—— 这是最难查的形态，直接排除。

### 5.2 方案 A：`SDRAM_CLK = ~clk`（fabric 取反，**推荐先走这条**）

```verilog
   sdram_dev #(.FREQ(27_000_000)) sdram (.clk(clk), .clk_sdram(~clk), ...);
```

- 相移 = 半周期 18.5ns **+**（取反 LUT + 布线 + IO 缓冲 ≈ 2~5ns）。取反**只能延迟、不能提前**
  ⇒ 实际相移**只会 ≥180°，不可能退化成 0°**，这条性质本身很值钱。
- 预算（27MHz，颗粒 Tsu≈1.5ns / Th≈1ns）：**建立余量 14~20ns、保持余量 15ns+**，压倒性。
- **这套拓扑仿真里已经在跑**：`devices/sdram/run.sh` 的 1200 笔事务 + 6 个负例全是
  `clk_sdram = ~clk`；参考工程自己的 `SIM_PLL` 路径写的也是 `clk_sdram = ~sys_clk`
  （`sdram_32b_top.v:38-41, 67-71`）。
- ⚠ **与本仓库那个"派生时钟前科"不是一回事**：`CLK_DIV2`（`pico_dbg_top.v:80-106`）是拿
  fabric 分频出的时钟去 **clock 整个 SoC**，0.85ns 跨列偏斜打穿 hold；而 `clk_sdram` 在
  控制器里**只驱动 `SDRAM_CLK` 这一根输出脚**（`sdram_32b.v:141`，全文件仅此一处），
  **不 clock 任何寄存器** ⇒ 没有 hold/偏斜那类问题。
- 附带好处：SoC 继续用 pin4 直连的 27MHz ⇒ §5.3 那条"换全局时钟来源"的风险**直接消失**。
- 未知项（我跑不了综合，要你自己看）：nextpnr 对"非时钟网驱动 IO"的 warning、以及它时序
  报告里这根脚的数。27MHz 下这是"看一眼报告"的级别，不是设计风险。

### 5.3 方案 B：PLL 的 `clkoutp`（参考工程用的）

```verilog
   Gowin_rPLL pll(.clkin(clk), .reset(1'b0), .clkout(cpu_clk), .clkoutp(clk_sdram), .lock());
   // FBDIV_SEL=1, IDIV_SEL=1, ODIV_SEL=32, FCLKIN="27"
```

- 参考工程在同一块板上跑通过（⚠ 它 README 里那个 140.92MHz **是自检 top 的数**，不是 SoC 的）。
- 买到的只有"相位精确、工具可约束"这两点；27MHz 的余量本来是 14~20ns，**为它引入 PLL 不划算**。
- 什么时候值得：**主频 ≥54MHz**（半周期只剩 9.25ns，取反延迟要吃掉 20~50% 的余量）、
  要工具保证的相位、或者将来上 DDR。
- ⚠ 参考工程是连 SoC 时钟也换成 `pll.clkout` 的。那一步要**单独上板验**（blinky/串口），
  别和 SDRAM 的其它改动混在一起。

**仿真**：iverilog 没有 `rPLL`，**只有方案 B 需要**替身。照 `rtl-design/sim_cells.v` 已有套路，
在 `ifdef __ICARUS__` 段里加（同一个文件仿真/综合都进源文件清单，综合里展开为空）：

```verilog
`ifdef __ICARUS__
module rPLL #(...)(input CLKIN, output CLKOUT, output CLKOUTP, ...);
   assign CLKOUT = CLKIN;  assign CLKOUTP = ~CLKIN;  assign LOCK = 1'b1;
endmodule
`endif
```

方案 A 不需要替身 —— `~clk` 本来就是仿真的写法。

### 5.4 要一次说死就在板上 A/B

参考工程的**自检 top**（`sdram_32b_top.v`：自检 FSM + 串口报文；时钟 pin4、串口 pin69，
与我们同板同脚）把 SDRAM_CLK 的来源做成三选一（`~sys_clk` / PLL `clkoutp` / `sys_clk`），
各出一版比特流比报错数。这样**把时钟问题从 SoC 集成里隔离出来**，一次实验只回答一个问题。

### 5.5 如果选 PLL：除了 §5.3 的例化，还要做这些

1. **搬文件**：参考工程 `gowin_rpll/gowin_rpll.v`（72 行）→ `tops/dbg/gowin_rpll.v`，**原样**。
   它的 defparam 已经把 `FBDIV_SEL=1 / IDIV_SEL=1 / ODIV_SEL=32 / FCLKIN="27"` 定好 ⇒
   `clkout` 正好 27MHz。**一点都不能偏**：UART 分频（`DBG_RELOAD=233`）、`sdram_32b` 的 `FREQ`、
   `REF_PERIOD` 默认 384 拍，全按 27MHz 算。
   ⚠ 文件里 `DEVICE = "GW2A-18C"`（IP 是给 PG256 封装的同款 die 生成的），我们目标是
   `GW2AR-LV18QN88C8/I7`。rPLL 在片内、不占封装脚，正常应无碍；若 nextpnr/pack 对此有意见，就改这一行。
2. **源文件清单**：`tops/dbg/Makefile:73` 的 `board_extra_srcs = $(dbg_srcs)` 加上
   `$(ROOT)/tops/dbg/gowin_rpll.v`。`board_srcs` 会把它同时带给综合与 `make check` ✓
   （不需要像参考工程那样另写 `.ys`）。
3. **`rtl-design/sim_cells.v` 加 `rPLL` 仿真替身**（**只有选 PLL 才需要**）。下面这份**已实测**：
   不带它 iverilog 报 `error: Unknown module type: rPLL`；带上它，参考工程那份 `gowin_rpll.v`
   能正常 elaborate，且 `CLKOUTP == ~CLKOUT`。

```verilog
`ifdef __ICARUS__
// rPLL 仿真替身：CLKOUTP 取反模拟 180°（与参考工程 SIM_PLL 路径同义）
module rPLL #(
   parameter FBDIV_SEL = 1, IDIV_SEL = 1, ODIV_SEL = 32,
   parameter FCLKIN = "27",
   parameter DYN_IDIV_SEL = "false", DYN_FBDIV_SEL = "false", DYN_ODIV_SEL = "false",
   parameter PSDA_SEL = "1010", DYN_DA_EN = "false", DUTYDA_SEL = "1000",
   parameter CLKOUT_FT_DIR = 1'b1, CLKOUTP_FT_DIR = 1'b1,
   parameter CLKOUT_DLY_STEP = 0, CLKOUTP_DLY_STEP = 0,
   parameter CLKFB_SEL = "internal",
   parameter CLKOUT_BYPASS = "false", CLKOUTP_BYPASS = "false", CLKOUTD_BYPASS = "false",
   parameter DYN_SDIV_SEL = 2,
   parameter CLKOUTD_SRC = "CLKOUT", CLKOUTD3_SRC = "CLKOUT",
   parameter DEVICE = "GW2A-18C"
)(
   input  CLKIN, RESET, RESET_P, CLKFB,
   input  [5:0] FBDSEL, IDSEL, ODSEL,
   input  [3:0] PSDA, DUTYDA, FDLY,
   output CLKOUT, CLKOUTP, CLKOUTD, CLKOUTD3, LOCK
);
   assign CLKOUT   = CLKIN;
   assign CLKOUTP  = ~CLKIN;      // 180°
   assign CLKOUTD  = CLKIN;
   assign CLKOUTD3 = CLKIN;
   assign LOCK     = 1'b1;
endmodule
`endif
```

   ⚠ **22 个 parameter 一个都不能少**：wrapper 用 `defparam` 逐个赋值，少一个就报
   `parameter not found`（列表见参考工程 `gowin_rpll.v:43-70`）。
   ⚠ 替身包在 `ifdef __ICARUS__` 里（`sim_cells.v` 已有套路）：iverilog 预定义它、yosys 不定义
   ⇒ 同一文件仿真生效、综合里展开为空，不会和 Gowin 原语库里的真 `rPLL` 撞名。
4. **建议把 `lock` 并进复位链**（参考工程忽略它）：
   `wire rst_n = rst | (rst_cnt != 8'h00) | ~pll_lock;`
   理由：`rst_cnt` 是在 PLL 时钟上跑的，256 拍 ≈ 9.5µs 可能**短于 PLL 锁定时间** ⇒ 可能带着还没
   稳的时钟就把 SoC 放出来。加它零成本。（要更讲究就让 lock 过两级同步再进复位；不过现在
   `rst`/按键本来就是直接进的，风格一致。）
5. **`CLK_DIV2` 那条老路要一起处理**：现在 `ifdef CLK_DIV2` 把 `cpu_clk` 换成 fabric 二分频
   （已知在板上不出时钟）。有了 PLL，`clkin` **必须**取 pin4 的原始 27MHz —— 那条分支要么删、
   要么明确保留会与 PLL 冲突。别让两个时钟源并存。
6. **时序约束**：今天 pnr 命令行（`Makefile:500-503`）**没有任何频率约束**（日志里
   `PASS at 12.00 MHz` 是 nextpnr 的默认值，不是我们的时钟）。挂上 PLL 之后要看 `make full`
   报告里时钟频率被算成多少：若工具没从 rPLL 参数推出 27MHz，就得给约束（`--freq 27` 或 SDC）。
   这是仓库的既有问题，不是 PLL 引入的。
7. **PLL 的真实相位仿真验不了**：替身写的是 `CLKOUTP = ~CLKIN`，等于 §5.2 的方案 A ⇒
   采用 PLL 之后，**仿真仍然只验证了 `~clk` 那套拓扑**；PLL 的相位只能上板看 §5.4。
8. **上板顺序**：单独一步 —— 只加 PLL、SDRAM 先不接，验 blinky/串口 + 看 fmax/资源变化，
   再上 SDRAM。一次只改一件事。
9. 资源：+1 rPLL（芯片有 2 个，现在 0 用）。PLL 输出本来就在全局时钟脊上，
   **不需要**像 `CLK_DIV2` 那样再插 BUFG。

## 6. `tops/dbg/dbg.cst`：55 行 SIP 键合脚

参考工程 `sdram_32b.cst` 里那 55 行用的是**封装内 SIP 键合坐标**（`IOR11B` / `IOL13A` /
`IOR44B` …），**不是 package 脚号** —— 所以它们不占 QFN88 的 IO 位，与我们现有那些
package 脚**不冲突**（这一条早先是用 apicula chipdb `GW2A-18C.pickle` 核对过的：
那 55 个 site 在 `sip_cst` 里，不在 `pinout['GW2AR-18C']['QFN88']` 里）。**贴之前再核对一遍。**

- 直接照抄那 55 行（端口名对齐就可以），**不要**重复贴 `sys_clk/s1/led[0..5]` 那几行
  （同一个 signal 两条 `IO_LOC` 会报错）；我们的 `clk`/`rst`/`led` 已经是同样的脚
  （`clk=4`、`rst=88`、`led[0..3]=15..18`，参考工程用 `led[4]=19`、`led[5]=20`）。
- 共享的板级脚只有 4/88/69/15..20 这几个；SDRAM 那 55 个不与它们相交。
- `O_sdram_clk` 在参考里就是普通 `LVCMOS33` 输出（不是专用时钟脚）✓。

## 7. 上电顺序与那 200 µs

- 数据口 ready 从上电到可用约 **5415 拍（200.6 µs）**：soc 那条 256 拍复位链**之后**，
  控制器内部还要等 200 µs + 走完 precharge/2×refresh/MRS。
- 这段时间访问 SDRAM 会**停在 ready 握手上**（不是报错，是协议规定的等 ready；
  `bus_reg_slice` 与 DMA 的 `S_RD_RDY/S_WR_RDY` 都是"等 ready 才抬 valid"，所以不会丢事务）。
- 想避免"CPU 一上电就撞上 200 µs"，两条路：
  1. 启动流程里先读配置口 `STATUS.init_done`（**配置口不依赖初始化完成**，随时可读）；
  2. 或者干脆让 bootcode 先做别的事，SDRAM 留到第一次真要用时再说。

## 8. DMA 通路（已核对，兼容）

- `dma_ctrl.v` 的 `SRC/DST` 是 **32 位**（`+0x00/+0x04`），够得到 `0x0080_0000` ✓。
- DMA 主机侧是"`S_RD_RDY: if (m_req_ready) → S_RD_WAIT`，再等 `m_req_done`"
  （`dma_ctrl.v:271-282`），即**先等 ready 再抬 valid**，与本设备（窗口层/字级层的 ready
  都带下层状态）兼容；ready 中途掉了也只是多等，不会丢事务 ✓。
- 代价：经窗口层的**对齐**访问每笔 +1 拍（读 7 / 写 8，字级层是 6/7）。
  `doc/dma-design.md` 里的"6.00 拍/次"是 **dst=GPIO** 测的；把 SDRAM 当源或目标之后
  要**重新量**（设备侧多 1 拍，而且 SDRAM 是共享瓶颈：一次 4 字节搬运要读+写各一笔）。
- 想给 DMA 省掉那 1 拍的话，可以将来再开一个"字级口"（第三个设备号）专门给 DMA 用；
  现在没必要，先把窗口口跑通。

## 9. 验证清单（按 AGENTS.md 的最小相关子集，各跑一轮）

| 顺序 | 命令 | 为什么要跑 |
|---|---|---|
| 1 | `make -C tops/dbg check` | 加设备口最经典的错是**宽度/越界**（`dev_addr[12]` 越界 iverilog 会报、yosys **不报**），elaborate 就能拦住 |
| 2 | `make sdram_tb` | 设备自身正例（不依赖 `rtl_srcs`，北桥改坏了它照样能跑） |
| 3 | `bash devices/sdram/run.sh all` | 正例 + 6 个负例（证明测试有检验力） |
| 4 | `bash test-instr/autotest/run_owner.sh` | 动了 `north_bridge_v2.v` / `bus_ctrl_reg.v` ⇒ 按 AGENTS 的对应表跑 36 项所有权 |
| 5 | `bash test-instr/autotest/run_mem.sh` | 地址译码改动 ⇒ 内存图回归 |
| 6 | `bash test-instr/autotest/run_ramwin.sh` | 非对齐窗口的 **CPU 级**回归（`ram_win_adapter` 那套语义），SDRAM 走同一套口径，值得对着看 |
| 7 | 上板前先 `make full`，看 **nextpnr 的 fmax/资源** 和两件事：① `clk_sdram = ~clk`（方案 A）有没有「非时钟网驱动 IO」的 warning、那根脚的时序数；② `O_sdram_clk` 是普通 IO，参考工程没给它频率约束 | AGENTS 规定综合/布线由**人**跑；①这一步是方案 A 唯一的未知项 |

⚠ 第 4-6 条要人自己跑或明确授权 —— 整套 autotest 15 套跑一遍好几分钟，别重复跑。
`run_breath.sh` 一直是 FAIL（工具链 `g_spin_max` 未知指令），与本改动无关。

## 10. 明确留到下一轮

- **把程序的数据段/堆搬进 SDRAM**：要动 linker script、`crt0.s`（现在 `sp=0x4000`）
  和 ABI 约定。第一阶段建议只把"大块缓冲 / 帧缓冲 / malloc 堆"放过去，代码与栈先不动。
- **代码放 SDRAM**（当指令存储器）：现在 CPI≈9（8 拍取指），经窗口层还要 +1~2 拍，
  没有 icache 的话不划算。先把数据放过去，代码留 RAM。
- **给 DMA 的字级口**（省那 1 拍）。
- **窗口层加基址参数**（`BASE` 减法器），把窗口从"必须 8MB 对齐"松绑到"放哪都行"。
- **刷新周期随主频自适应**：`REF_PERIOD` 默认 384 拍是按 27MHz 算的（tREFI 15.625µs）；
  换主频必须重算，否则要么浪费刷新带宽、要么超 tREFI（颗粒模型会报）。
