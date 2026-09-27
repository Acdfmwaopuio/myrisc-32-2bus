# MyRISC-32 硬件在线调试系统设计思路

> 目标：一块固定的 bitstream 上，通过一条双向通信总线**在线下载微码与数据、导出 RAM 与寄存器状态、并按微码步/指令步受控执行**，不再为每次微码或程序改动重新综合。
>
> 状态：设计思路（未实现）。文中所有"改动点"均以现有 RTL 为准。
>
> 延伸阅读：`doc/debug-system-mcu-bridge.md` —— 用 MCU（MicroPython）作调试中介、
> 以 SPI/并行链路替代 UART 的方案分析，以及 FPGA/MCU 的职责再划分。

---

## 0. 先把"不需要重新综合"说准确

"不重综合"有两种含义，必须区分：

| 含义 | 是否能做到 | 说明 |
|------|-----------|------|
| 改**微码**不重综合 | ✅ 可以 | 前提是把 `mcode` / `opcode_entries_map` 从只读初值存储改成**可写 BRAM**，由调试器写入 |
| 改**程序镜像**（RAM 内容）不重综合 | ✅ 可以 | 前提是调试器能作为**总线主机**写内存（现在程序靠 `virt_sram.v` 的 `$readmemh` 在综合时烧进去） |
| 改**RTL**不重综合 | ❌ 不可能 | 调试基础设施本身要一次性加进去；但加完之后，日常迭代只动微码和内存 |

所以真正的工作模式是：

```
一次性：加调试模块 + 可写微码 RAM ──► 综合一次
之后：  mcode_srcs → mcode_packer → 主机下载 ──► 直接跑（秒级）
        汇编 → hex → 主机下载到 RAM ──► 直接跑（秒级）
```

这会把现在"改一个微码字 → 重跑 yosys/nextpnr → 烧板"的分钟级循环压到秒级，是这套系统最大的收益。

---

## 1. 总体架构

```
                         PC 主机 (mrdb)
                              │  USB / UART,  帧协议 + CRC
                              ▼
┌───────────────────────────────────────────────────────────────┐
│ FPGA (pico_top / soc)                                          │
│                                                                │
│  dbg_uart ──► dbg_module (DM)                                  │
│                ├─ 命令状态机 / 帧解析                           │
│                ├─ 断点比较器 (PC / 总线地址)                     │
│                ├─ 单步控制器 (stall_req)                        │
│                ├─ 总线主机 (读/写 RAM，批量流式)  ──┐            │
│                ├─ 微码写口 (mcode/oem)            │            │
│                └─ CPU 状态口 (stall / PC / regA / 状态回读)      │
│                                                   │            │
│   cpu (可被 stall)  ──req──►  [总线 mux] ──► north_bridge ──► hsb_ram / usart / intr_ctrl
│                                        ▲                       │
│                                        └── DM 作为第二主机 ─────┘
└───────────────────────────────────────────────────────────────┘
```

四个关键接口，全部是**加性改动**，不动现有微码语义：

1. **停机口**：`dbg_stall` 进 CPU，冻结微程序与所有写使能（见 §3.1）
2. **总线口**：DM 作为第二主机接入 `north_bridge`，CPU 停时独占总线（见 §3.2）
3. **微码口**：`mcode` / `oem` 增加写端口（见 §3.3）
4. **状态口**：`regf` 已有 `regA/regV` 调试读口可直接复用；再加 PC/mpc/opcode 回读（见 §3.4）

---

## 2. 传输层：一条双向字节流总线

### 2.1 物理层

- **独立调试 UART**，不要复用 SoC 里的 `usart1`。理由：调试通道必须在 CPU 停机、甚至 CPU 被跑飞时依然可用，不能依赖 CPU 去读写串口寄存器。
- 板级前提：`tops/pico_top.v` 现在只引出 `gpio`、`mclk`，`tops/pico.cst` 也只有 clk/rst/gpio。**需要从 Tang Nano 20K 原理图确认 BL616 桥的 UART 对应哪两个 FPGA 引脚，加进 cst**，否则无法建立这条链路。
- 波特率取 1–3 Mbaud（`usart-tx/rx` 的分频器足够）。64KB dump 在 3Mbaud 下理论约 0.17s，加帧开销约 0.3s，可接受。

### 2.2 帧格式

```
SOF(7E) │ CMD(1) │ SEQ(1) │ LEN(2,LE) │ PAYLOAD[LEN] │ CRC16(2,LE)
```

- CRC16-CCITT 覆盖 `CMD..PAYLOAD`。
- 停等 ARQ：`SEQ` + 应答帧，主机超时重传。UART 会丢字节，没有重传的调试链路在长时间 dump 时一定会出错。
- 批量操作不要"每字一问一答"，用**流式阶段**：一条命令给出首地址和长度，随后连续发数据帧，DM 内部地址自增，最后回一条带校验结果的应答。

### 2.3 命令集（建议）

| 组 | 命令 | 说明 |
|----|------|------|
| 链路 | `PING` / `ID` / `GET_STATUS` | 版本、能力位、链路存活 |
| 执行 | `HALT` `RUN` `RESET` | 复位的是 CPU，不是整板 |
| 单步 | `STEP_CYCLE n` / `STEP_MICRO n` / `STEP_INST n` | 三种粒度，见 §3.5 |
| 控制 | `SET_PC` / `RUN_UNTIL addr` | `RUN_UNTIL` = 临时断点，用于 step over |
| 寄存器 | `REG_READ idx,cnt` / `REG_WRITE idx,cnt,data` / `SNAPSHOT` | 一次读回全部架构状态 |
| 内存 | `MEM_READ addr,len` / `MEM_WRITE addr,len` / `MEM_FILL` | 流式批量，程序镜像走这里 |
| 微码 | `MC_WRITE bank,addr,len` / `MC_READ` | `bank` 区分 mcode / oem |
| 断点 | `BP_SET idx,addr,type` / `BP_CLR` / `BP_LIST` | type = PC / 数据写 / 数据读 |
| 跟踪 | `TRACE_CTRL` / `TRACE_DUMP` | 后续阶段的环形 trace 缓冲 |

命令名可以刻意对齐 `tbs/debugger-v2/DESIGN.md` 里的 `s/n/r/d/w/b`，主机 CLI 保持同一套肌肉记忆。

---

## 3. 关键技术决策

### 3.1 停机：用"冻结"而不是门控时钟（最重要的一条）

最直觉的做法是给 CPU 门控时钟。但在这个设计里它有一串麻烦：

- CPU 内部**正负沿都在用**：`mcode_ctrl_v2` 用 `negedge`，`pcptr` 用 `posedge ~clk`，`regf` 用 `~clk`。门控时钟要保证两个相位都不出毛刺，容易翻车。
- 门控 cpu 时钟的同时，`north_bridge` / `hsb_ram` **不能被门控**（否则 DM 访问不到 RAM），于是调试期出现双时钟域，微码 BRAM 的读口在 gated 域、写口在自由域，需要真双口 BSRAM 且要保证 yosys 能推断出来。

**推荐做法：不门控时钟，改为"冻结"。** CPU 时钟一直跑，`dbg_stall` 一拉高：

| 位置 | 冻结内容 |
|------|---------|
| `mcode_ctrl_v2` | `mpc` 不前进、`opcode` 不更新、`entry` 不更新、`ctrl_signal` 不重载 |
| `mctrl_signal_bitmap_v2.vh` | `req_valid`、`rf_we`、`ir_we`、`dtmp_we`、`pc_branch_en` 全部与 `~dbg_stall` 相与 |
| `pcptr` | `branch_en` 被屏蔽，PC 不动 |
| `regf` | 写使能 `rf_we` 被屏蔽，寄存器组保持 |

这样：

- ✅ 无门控时钟、无双时钟域、无 BSRAM 双口推断风险；
- ✅ 停机期间 `req_valid=0`，总线空闲，DM 可以安全地当第二主机；
- ✅ 停机期间 CPU 状态是静止的，DM 可以**慢慢**（几十个 UART 往返）读寄存器而不用担心不一致——**不需要任何快照硬件**；
- ✅ 需要让 CPU 走一步时，只是把 `dbg_stall` 放开若干个时钟，逻辑上完全等价于"停-走"。

已知限制（写进文档，别踩）：

1. **多周期功能单元不受 stall 冻结**。`divider_32`/`multiplier_32` 的 `start` 是 `operate` 的组合函数，而 `operate` 来自被冻结的 `ctrl_signal`，所以 stall 期间除法器会自己跑完、`done` 置起。结果是：复位运行后那条等待 `alu_done` 的微指令会立即满足。对单步调试无碍（那一步会正常完成），但"精确冻结在除法中途"做不到，除非额外给 `div32/mul32` 加 stall。
2. **`alu_res` 是每拍无条件更新的流水寄存器**（`always@(posedge clk) alu_res = alu_res_comb;`）。停机期间它照旧翻转。它只喂 `req_addr`，而 `req_valid` 已被屏蔽，所以无副作用。若 DM 要读它做状态导出，需注意它不是冻结值。
3. `dbg_stall` 必须能**异步于停机点**生效一次，且要在下列安全点才允许被拉高，否则可能停在半笔总线事务上——见 §3.5。

### 3.2 DM 作为第二总线主机

CPU 只有一个主机口（`cpu.req_*`），`north_bridge` 是从机。让 DM 也能访问内存，最省事的位置是 **`soc.v` 里 `north_bridge` 之前加一层 mux**：

```verilog
wire dbg_owns_bus = dbg_stall;              // 只有 CPU 停住时 DM 才独占

assign nb_req_valid = dbg_owns_bus ? dbg_req_valid : cpu_req_valid;
assign nb_req_we    = dbg_owns_bus ? dbg_req_we    : cpu_req_we;
assign nb_req_addr  = dbg_owns_bus ? dbg_req_addr  : cpu_req_addr;
assign nb_req_wdata = dbg_owns_bus ? dbg_req_wdata : cpu_req_wdata;
assign nb_req_byte_en = dbg_owns_bus ? dbg_req_byte_en : cpu_req_byte_en;

// 应答广播给两边，CPU 停机期间天然忽略
assign dbg_req_done  = nb_req_done;
assign dbg_req_ready = nb_req_ready;
assign dbg_req_rdata = nb_req_rdata;
```

因为互斥由 `dbg_stall` 保证，**不需要仲裁器**，也就没有死锁风险。将来若要"不停机偷看内存"，再升级为带优先级的仲裁。

DM 侧做一笔总线事务（以写为例）：

```
req_valid=1, req_we=1, addr, wdata, byte_en=4'hF
  → 等 req_ready
  → 等 req_done
  → req_valid=0
  → 等 req_ready 回到 1
```

注意 CPU 读回数据时在 `cpu_2bus_ver.v` 里按 `req_byte_en` 做了字节通道屏蔽（`req_rdata[15:8] = req_byte_en[1] ? ... : 0`）。**DM 读子字时必须自己做同样的屏蔽**，否则 `lb` 语义会不对。

### 3.3 微码 RAM 可写

现在 `mcode_ctrl_v2.v` 里：

```verilog
reg [31:0] mcode [0:1023];
reg [15:0] opcode_entries_map [0:255];
initial begin $readmemh("./data/mcode_init.hex", mcode); ... end
```

综合时这是"带初值的只读存储"，改一个微码字 = 重综合。要热更新：

1. 抽出一个显式的存储模块 `mcode_ram`（**真双口**）：
   - 端口 A：CPU 读，`always@(posedge cpu_clk)`，地址 `mpc` / `din`
   - 端口 B：DM 写，`always@(posedge clk)`，地址/数据来自调试总线的 `MC_WRITE`
   - 用 `(* ram_style = "block" *)`，并在综合后用 `nextpnr` 报告确认落在 **BSRAM** 而不是 LUTRAM
2. **加 bank 选择**：`dm_mc_bank` 选择写 `mcode` 还是 `opcode_entries_map`。改指令集一定会同时改 `oem`，两个都要可写。
3. **`initial $readmemh` 降级为"上电缺省值"**，不再作为唯一来源。若 yosys 对"带初值 + 带写口"的 BSRAM 处理不理想，就直接去掉初值，约定**上电后主机必须先下载微码再 RUN**；DM 状态寄存器里给一个 `mcode_loaded` 位，未下载时拒绝 RUN，避免跑飞。
4. **写入时序**：必须在 `dbg_stall=1` 期间写。写完可 `MC_READ` 回读校验，然后复位微码时序（让 `mpc=0, opcode=0`，从取指公操作重新开始）再 RUN。

> 这一步是整个方案里**收益最大、也是唯一有综合风险**的一步，建议在仿真里先把 `mcode_ram` 单独跑通再上板。

程序镜像同理：`MEM_WRITE` 通过总线写进 `hsb_ram`，`virt_sram` 完全不用改。

### 3.4 状态导出：靠停机保证一致性

架构状态清单和取法：

| 状态 | 取法 | 需要改 RTL？ |
|------|------|-------------|
| r0–r15 | `regf` 已有 `regA/regV` 调试读口 | 只需把 `regA(4'b0)` 改接 DM |
| PC | `pc_pointing` 内部 wire | 加成 `dbg_state` 输出 |
| mpc / opcode / micro-step | `mc_mpc` / `mc_opcode` | 同上；`step` 现在只在 `ifdef test` 里，建议常开 |
| iret_addr / isr_running | 内部 reg | 同上 |
| ALU 标志 | `alu_*F` | 同上 |

因为停机是"冻结"而不是"断电"，这些值在停机期间是静止的，**逐字节通过 UART 慢慢读不会不一致**，不需要为了原子性造快照寄存器组。这是 §3.1 选型的直接红利。

寄存器**写**：在 `dbg_stall` 期间把 `regf` 的 `wa/wd/we` 从 DM 侧覆盖即可（`we` 由 DM 产生一个脉冲，走同一个自由时钟）。PC **写**：`pcptr.v` 里那段被注释掉的 `fw_en` 正是干这个的，恢复成仅调试使用的 `fw_en/fw_val`，然后复位微码时序。这与现有仿真调试器 `jmp` 命令"force PC + 清 `mc.step`/`opcode`"是同一套语义，只是从 `force` 变成 RTL 端口。

### 3.5 单步语义：三种粒度

`tbs/debugger-v2/tb.v` 里"吐一个时钟"的做法在硬件上要重新定义，因为硬件有总线等待。建议明确三种语义：

| 命令 | 语义 | DM 实现 |
|------|------|---------|
| `STEP_CYCLE n` | 放开 stall n 个时钟 | 计数器 |
| `STEP_MICRO n` | 每条微指令走完（mpc 前进一格，含等待总线/ALU 的周期） | 锁存当前 `mpc`，放开 stall 直到 `mpc != latched`，再拉回 stall |
| `STEP_INST n` | 每条指令走完（回到取指公操作） | 放开 stall 直到 `inst_done` 脉冲，再拉回 stall |

- `inst_done` 建议由 `mcode_ctrl_v2` 显式给出。现有微码里**每条指令最后一个微码字都把 `mctl_nrst` 拉低**（例如 `addi` 的第二字 `0x00002154`，bit26=0），于是 `mpc` 被复位到 0。所以 `inst_done` 可以是"`!mctl_nrst && mpc != 0`"的一拍脉冲，精确表示一条指令结束。这比在 tb 里用 `prtf`（`mc.step==0 && opcode!=0`）更干净，也不依赖 `ifdef test`。
- `STEP_MICRO` 的"锁存 mpc、跑到变化"定义，天然避开了"停在半笔总线事务上"的问题：mpc 发生变化说明上一微指令的等待条件已满足。停机后 `req_valid` 又被 stall 屏蔽，总线干净。
- `RUN` 到断点：在自由运行状态下比较 `pc_pointing`，命中即拉 `dbg_stall`。为了不错停，可以先用 `pc` 比较器请求停机，再用 §3.1 的屏蔽逻辑瞬间冻结；因为停机只是冻结、不需要等安全点，命中即可停。
- `RUN_UNTIL addr`：临时断点，用于实现 step over（把返回地址设为临时断点）。

### 3.6 微码级断点与 semihosting（顺手就能拿到）

`mcode_ctrl_v2.v` 的 `wait_sig_num` 已经有"卡死"语义：

```verilog
wtype_stop: ;   // mpc 不前进
```

`mux_macros.h` 里只生成了 `mc_wait_none(000)`、`req_ready(001)`、`req_done(010)`、`alu_done(011)`、`stop(111)`，**编码 4/5/6 从未被使用**。于是可以定义一个新的等待类型，例如：

```verilog
localparam wtype_dbg = 4;     // 调试陷入
...
wtype_dbg: ;                  // mpc 保持
assign dbg_trap = (wait_sig_num == wtype_dbg);
```

得到一个 `dbg_trap` 输出线连到 DM。它的价值：

- 写一个"全 0 控制信号 + wait=dbg"的微码字，就是**微码级断点指令**。因为微码现在可下载，主机可以现场把任意一条指令的任意一个微码字替换成它，实现"在微码第 k 步断下"——这是纯软件断点做不到的。
- 也可以做成 `DBG_PRINT`：命中后 DM 读几个寄存器、把数据经 UART 吐给主机，等价于给你们现在 tb 里那个 `prtf` 伪指令做硬件版 semihosting。

---

## 4. RTL 改动清单（加性，逐文件）

| 文件 | 改动 | 量级 |
|------|------|------|
| `cpu_2bus_ver.v` | 加 `dbg_stall` 输入；`regA` 改接 DM；`regf` 写口 mux；加 `dbg_state` 输出（pc/mpc/opcode/iret_addr/isr_running/flags）；`req_valid` 等屏蔽 | 中 |
| `mctrl_signal_bitmap_v2.vh` | 各写使能与 `req_valid` 相与 `~dbg_stall` | 小 |
| `mcode_ctrl_v2.v` | 抽 `mcode_ram` 双口存储；加 `stall` 冻结 mpc/opcode/entry/ctrl_signal；加 `wtype_dbg` + `dbg_trap`；加 `inst_done`；`step` 常开 | 中 |
| `pcptr.v` | 恢复并限定调试用的 `fw_en/fw_val` | 小 |
| `regf.v` | 已有 `regA/regV` 调试读口，可能只需接线 | 极小 |
| `soc.v` | 例化 `dbg_top`；加总线 mux；引出调试 UART 引脚；`dbg_rst` 并入 cpu 复位 | 中 |
| **新增** `debug/dbg_uart.v` | 裸 UART tx/rx + 小 FIFO（比现有 handshake-bus 包一层的 usart 更适合 DM 内部用） | 中 |
| **新增** `debug/dbg_module.v` | 帧解析、命令状态机、总线主机、断点比较、单步控制、微码写口、状态口 | 大 |
| `virt_sram.v` / `handshake_bus_ram_64K.v` | **不用改**（DM 走总线访问） | — |
| `tops/pico_top.v` + `pico.cst` | 引出 UART 引脚；时钟改成自由运行；（可选）加一颗 halt 指示灯 | 小 |

调试基础设施建议整体用 `` `ifdef DBG `` 包住，这样默认综合结果与现在完全一致，出问题可以一键退回。

---

## 5. 与现有仿真调试器统一

这是能省最多力气的一点。现在 `tbs/debugger-v2/tb.v` 的架构是"**时钟由 initial 块里的许可驱动**"（`cat > fifo` 喂命令，`$fgets` 阻塞）。上板后 CPU 时钟必须自由运行、由 DM 决定停走，两者语义不同，会导致 sim 里验过的东西板上不成立。

建议改成 **DM 为唯一节拍源**：

```
仿真：always #5 clk = ~clk;          // 自由运行
      输入源 = VPI FIFO（现成 vpi_fifo.c）
      被测对象 = soc + dbg_module（真实 RTL）
硬件：clk = 板载时钟自由运行
      输入源 = 调试 UART
      被测对象 = soc + dbg_module（同一份 RTL）
```

这样：

- `dbg_module` / `dbg_uart` 可以在 iverilog 里完整自测（包括 §3.3 的微码下载、§3.5 的单步），**上板前先把调试器自己调通**；
- 主机 CLI（`mrdb`）一份代码，`--sim <socket>` 和 `--tty /dev/ttyUSB1` 两个后端，命令集与输出格式完全相同；
- 现有的 `test_dbgr.sh` / `demo_regression.sh` 可以改造成回归脚本，跑 sim 后端；
- `force`/`release` 那套层次引用（`soc.cu.mc.step`）正式退役，改为 DM 端口，仿真与硬件行为一致。

---

## 6. 分阶段路线图（每阶段可独立验收）

| 阶段 | 内容 | 验收标准 |
|------|------|---------|
| **P0** | 帧协议 + `dbg_uart` + `dbg_module` 骨架；仿真后端 + `mrdb` CLI；`PING/ID/GET_STATUS` | iverilog 里 ping 通，CRC 与重传自测通过 |
| **P1** | `dbg_stall` 冻结 + 状态导出（PC/mpc/opcode/寄存器读，全部只读）；`STEP_CYCLE` | 上板能 halt、能读回 PC 与 r1–r15，与预期一致 |
| **P2** | DM 总线主机 + `MEM_READ/WRITE` 流式 | **主机下载程序 hex 到 RAM 并运行 → 不再重综合**（第一个大收益） |
| **P3** | `STEP_MICRO` / `STEP_INST` / `inst_done` / `SET_PC` / `RUN_UNTIL`；PC 断点 | 能逐微码步、逐指令步；step over 可用 |
| **P4** | `mcode_ram` 双口可写 + `MC_WRITE/READ` + `oem` 可写 | **改一段微码 → 下载 → 上板生效，不重综合**（第二个大收益）；并用 §3.6 的 `wtype_dbg` 做微码断点 |
| **P5** | 数据 watchpoint；环形 trace 缓冲（pc/mpc/opcode/总线地址）；`TRACE_DUMP` | 能抓"跑飞前 N 步"的现场 |
| **P6** | 主机侧 GDB RSP stub（`g/G/m/M/Z0`……） | `gdb` 直接 attach；源码级断点靠汇编器符号表 |

P0–P2 是"能用"，P3–P4 是你这次问的核心，P5 解决单步太慢、太扰动现场的问题，P6 是体验。

---

## 7. 针对本设计的风险与坑

1. **微码 BSRAM 双口推断**（最高风险）。`mcode` 1024×32、`oem` 256×16，必须落 BSRAM 不能落 LUTRAM。综合后**一定看 `nextpnr` 报告**。若推断失败，退路是把 `mcode_ram` 写成单口、只用自由时钟，地址在 `mpc` 与 DM 写地址之间 mux——因为停机时 CPU 不需要读微码，写优先完全安全。
2. **BRAM 资源**。`hsb_ram` 是 64KB×8 ≈ 512Kbit，在 GW2AR-18 上要吃掉约 29 块 BSRAM（共 46 块），已经是大头。微码 2 块、oem 1 块还行，**trace 缓冲要省着用**（例如 512×64b = 2 块），别一上来就 4KB 深。
3. **时序**。`tops/pico_top.v` 注释里写明 fmax ≈ 26.5MHz 而输入 27MHz 已属临界。加 DM 和总线 mux 会让时序更紧。缓解：DM 全部输出打拍、总线 mux 保持扁平、必要时把 DM 放在自由时钟的更慢分频域（跨域只走"请求/应答"握手，天然同步）。
4. **双沿时钟**。`mcode_ctrl_v2` 用 negedge、`pcptr`/`regf` 用 `~clk`。所有调试侧对这些模块的读写都必须按它们的有效沿来对齐，仿真里对 `dbg_stall` 的建立/保持要单独测。选"冻结"而非门控，正是为了不碰这个雷。
5. **`req_valid` 必须在停机时被强制为 0**，否则冻结的 CPU 会持续占用总线，`hsb_ram` 会停在 `st_done` 等 `req_valid` 撤销，DM 的事务就永远进不去。
6. **上电微码问题**。若按 §3.3 去掉 `$readmemh`，板子单独上电时微码是空的。必须让 DM 的 `GET_STATUS` 报 `mcode_loaded`，未加载时拒绝 RUN，否则表现为"上电就死"且难查。
7. **`pico_top` 的引脚前提**。当前只引出 `gpio`/`mclk`，串口引脚没引出来，这是要动手改板级约束的第一件事，建议先做掉再谈其他。
8. **非侵入式读取**（CPU 运行时读内存）需要总线仲裁，本期不做；等 P5 的 trace 缓冲落地后，很多场景就不需要了。

---

## 8. 一句话总结

> 用"**冻结**而不是门控时钟"拿到一个静止、可慢慢读的 CPU；用"**soc 里的总线 mux**"让调试模块在 CPU 停时当第二主机去读写 RAM 与下载程序；用"**可写微码 BSRAM**"把微码变成可热更新的固件层；用"**mpc 变化 / inst_done 脉冲**"两种精确定义实现逐微码步与逐指令步；再用一条**带 CRC 与重传的 UART 帧协议**把这些串到主机上。仿真与硬件共用同一份 `dbg_module` 和同一个主机 CLI，调试器自己先在仿真里被调试通过。
