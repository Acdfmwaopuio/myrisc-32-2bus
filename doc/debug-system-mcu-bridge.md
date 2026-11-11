# 用 MCU 作调试中介（MicroPython 桥）设计分析

> 关联文档：`doc/debug-system-design.md`（纯 UART 方案）
> 问题：能否用一个跑 MicroPython 的微控制器作中介，从而不止于 UART？
> 结论：**值得做，而且比纯 UART 方案更好**；但关键不在于"换个更快的串口"，而在于**重新划分 FPGA 与 MCU 的职责边界**。

---

## 0. 结论先说

三句话：

1. **链路本身（UART → SPI/并行）只是次要收益。** 真正的收益是：把"命令策略、批量搬运、脚本、重试、结果判定"这些**不需要周期精确**的东西全部搬到 MicroPython，让 FPGA 只保留"必须在本周期内响应"的最小逻辑。这直接缓解你的时序压力和 BRAM 压力。
2. **但有两件事绝对不能搬到 MCU**：**停机/单步的实时控制**、**断点比较**。这两个必须在本时钟周期内生效，MCU 的往返延迟（几十 µs 起）在这个尺度上等于不存在实时性。
3. **MicroPython 只做"策略层"，快速通路必须用 C/PIO/DMA。** 如果指望用 MicroPython 的 Python 循环去搬数据，你会得到比 UART 还差的吞吐。

推荐形态：**MCU 当"调试主机 + 协议网关"，FPGA 当"受控目标 + 薄寄存器/FIFO 窗口"**。

---

## 1. 为什么值得（六个具体收益）

| # | 收益 | 说明 |
|---|------|------|
| 1 | **时序/面积减压** | 帧解析、CRC、重传、命令状态机、dump 编排全部移出 FPGA。你现在 fmax ≈ 26.5MHz 对 27MHz 已临界，少一分组合逻辑就多一分余量 |
| 2 | **吞吐提升约一个数量级** | SPI @ 20–25MHz ≈ 2.5–3 MB/s，对比 UART 3Mbaud ≈ 0.3 MB/s。64KB 全量 dump 从约 0.3s 降到约 0.02s，trace 缓冲导出才真正可用 |
| 3 | **脱离 PC 工作** | MicroPython REPL 本身就是调试终端；SD 卡可存微码/程序/结果；可跑无人值守回归 |
| 4 | **REPL 取代 FIFO** | 现在是 `cat > /tmp/debugger.fifo`（无回显、无历史、无补全）。换成 `import mrdb; m = mrdb.DM(); m.halt(); m.dump_regs()` 是体验上的代差 |
| 5 | **能驱动外部激励** | MCU 的 GPIO 可以直接接 `soc` 的 `exti[4:0]`（`pico_top.v` 现在硬接 `5'b0`），做确定性中断测试；还能读回 `gpio`、用 `mclk` 测试点做频率计/示波器触发。⚠ 2026-11 起 `irq_map.v` 一位一个源，`exti[0..4]` 都是**独占**的中断号（INT0=2、INT1=3、EXTI2..4=7/8/9），不再与定时器/UART 线与，可以随便用 |
| 6 | **无线/远程** | ESP32 系列可 WiFi/BLE，远程跑测试、看波形、网页控制台 |

---

## 2. 核心：职责边界怎么划

这是整个方案唯一真正重要的设计决策。判据只有一条：**"这件事是否必须在本时钟周期内生效？"**

| 必须留在 FPGA（周期精确） | 可以搬到 MCU（人/脚本时间尺度） |
|---|---|
| `dbg_stall` 冻结（§3.1 of 主文档） | 帧封装/解析、CRC、序号、超时重传 |
| `step_cycle / step_micro / step_inst` 的**自治步进引擎** | 命令词法/语法、帮助、历史 |
| PC / 数据地址**断点比较器**、命中即停 | 断点表管理、条件表达式求值 |
| `inst_done` / `dbg_trap` / `req_valid` 等状态采样 | 状态轮询与格式化输出 |
| 总线主机事务（handshake 时序） | **dump 编排**：批量、分块、校验、重传 |
| 微码写口 + `mcode_ram` 双口 | 微码镜像读取（直接解析 `data/mcode_init.hex` 的 `@addr` 语法）与流式下发 |
| 寄存器 `regA/regV` 读口、写覆盖 | 寄存器扫描（r0–r15）、符号表、反汇编 |
| SPI 从机 + 收发 FIFO | 与 PC 的 USB/WiFi 链路、SD 日志、脚本 |
| （可选）trace 环形缓冲 | trace 导出、用符号表还原成源码视图 |

一句话：**FPGA 做"手脚"，MCU 做"大脑"。**

顺带一个混合模式：**复杂条件断点**可以由"FPGA 粗触发 + MCU 判定"实现——FPGA 命中地址就停机，MCU 读状态判断条件是否真成立，不成立就继续跑。慢，但表达能力无限，且不需要动 RTL。

---

## 3. FPGA ↔ MCU 链路选型

| 方案 | 速率量级 | 引脚 | FPGA 侧代价 | 评价 |
|------|---------|------|------------|------|
| **SPI 从机 + 寄存器 + 双 FIFO** | 2–3 MB/s | 4 | 小（需异步过采样采样 SCK） | ✅ **推荐起点** |
| 并行总线（8/16 位 + 选通） | 20–60 MB/s | 12–20 | 中（需同步 FIFO/CDC） | 大批量 trace 才值得 |
| QSPI | 中高 | 6 | 中 | 收益不如并行明显 |
| 异步 FIFO / mailbox 模型 | 高 | 视物理层 | 中 | 与上面组合使用 |
| 复用现有 handshake 总线作为从机口 | — | 视物理层 | 小 | 协议你已有文档，语义统一 |

**推荐：FPGA 侧做"SPI 从机 + 命令寄存器组 + TX/RX FIFO"，对内以一个 handshake-bus 从机呈现。** 理由：

- 4 根线（SCK/MOSI/MISO/CS）就够，Tang Nano 20K 的排针完全放得下，不受引脚限制；
- 复用你已有的 handshake 总线协议（`agent/握手总线协议.md`），寄存器块天然能当从机挂在 `north_bridge` 后面；
- 关键是**把"寄存器访问"和"批量流式"分成两条路**：寄存器访问走命令寄存器（几字节一次），批量 dump/load 走 TX/RX FIFO（连续读数，零地址开销）。

> 注意：MCU 的 SPI SCK 与 FPGA 的 27MHz 主时钟**异步**。不要用 SCK 当时钟去驱动逻辑，用你已有的过采样思路（`legacy/uart/uart-rx.v` 里 16× 过采样就是同一套技术）：用 FPGA 主时钟去采 SCK 边沿，要求 `f_clk ≥ 4~8 × f_sck`。27MHz / 4 ≈ 6MHz 最稳，27/8 ≈ 3.4MHz 更保守。想跑到 25MHz 就得先把 FPGA 主时钟提高或改用同步并行口。

---

## 4. MCU 选型

| 板子 | 优势 | 顾虑 |
|------|------|------|
| **RP2040 (Pico)** | PIO 8 个状态机可自定义任意链路（并行/时序精确）；硬件 SPI；USB CDC；MicroPython 一等公民；264KB RAM 够缓冲 | 无无线；PIO 编程有学习成本 |
| **ESP32-S3** | WiFi/BLE；PSRAM（大缓冲）；LCD_CAM 并行接口可做高速并行链路 | 功耗高；WiFi 时延抖动；MicroPython SPI 上限一般 |
| **RP2350 (Pico 2)** | 更强 PIO + 更高主频 | 生态稍新 |
| STM32 系列 | SPI+DMA 强 | MicroPython 支持参差 |

**建议：先用 RP2040。** 硬件 SPI 足够跑通全部功能，需要高速并行时再上 PIO；调试链路本身是"偶发、可控"的流量，无线不是刚需。

⚠️ 命名撞车提醒：你现在的板级文件叫 `tops/pico_top.v` / `pico.cst`，指的是 Tang Nano 20K。如果再引入一块 Pico（RP2040），文件命名会非常混乱，建议新的桥接固件放 `bridge/` 或 `mcu/` 目录，别也叫 pico。

---

## 5. FPGA 侧寄存器映射（MCU 视角）

沿用主文档的状态/控制分组，压成一个 SPI 可寻址的扁平空间（地址 = 字节偏移）：

| 偏移 | 寄存器 | 说明 |
|------|--------|------|
| 0x00 | `ID/VER` | 版本 + 能力位（有无 muldiv、有无 trace、微码尺寸） |
| 0x01 | `STATUS` | halted / mcode_loaded / bp_hit / bus_busy / trap |
| 0x02 | `CTRL` | halt / run / reset / seq_reset |
| 0x04 | `PC` | 读：`pc_pointing`；写：配合 `CTRL.seq_reset` 设 PC |
| 0x05 | `MPC` | 微地址 |
| 0x06 | `OPCODE_STEP` | opcode[15:8] + micro-step[7:0]（把 `ifdef test` 里的 `step` 常开） |
| 0x07 | `FLAGS` | `isr_running` / `iret_addr` 低 16 位（`iret_addr` 的**真身**在 `intr_ctrl` 的 MMIO `0x3E0`，CPU 侧只是透读 `cpu.iret_addr_in`） |
| 0x08 | `REGA` / 0x09 `REGV` / 0x0A `REGWD` | 寄存器扫描与写入（`regf` 现成的 `regA/regV`） |
| 0x10 | `MEM_ADDR` / 0x11 `MEM_WDATA` / 0x12 `MEM_CTRL` / 0x13 `MEM_RDATA` / 0x14 `MEM_STATUS` | 单笔内存访问 |
| 0x18 | `MC_ADDR` / 0x19 `MC_DATA` / 0x1A `MC_CTRL`(bank+we) / 0x1B `MC_STATUS` | 微码写入 |
| 0x20 | `BP0..BP3_ADDR` / 0x24 `BP_CTRL` / 0x25 `BP_HIT` | 断点 |
| 0x28 | `STEP_CTRL` / 0x29 `STEP_COUNT` / 0x2A `STEP_COND` | **自治步进引擎**（见 §7） |
| 0x2C | `TRACE_CTRL` / `TRACE_ADDR` / `TRACE_DATA` | 环形 trace |
| 0x30 | `TX_FIFO` | 读：批量数据出（dump） |
| 0x34 | `RX_FIFO` | 写：批量数据入（load） |
| 0x38 | `FIFO_STATUS` | 空/满/半满、溢出标志 |

**批量路径**：写 `MEM_ADDR` + `MEM_CTRL.stream_read` 后，FPGA 自行把连续数据推进 `TX_FIFO`，MCU 用一次大 `SPI.readinto` 搬走几百字节；写侧同理走 `RX_FIFO`。这是吞吐的关键——**绝不要"一个字一次 SPI 事务"**。

---

## 6. 两个必须避开的坑

### 6.1 不要把 FPGA 的主时钟交给 MCU（除非只为 bring-up）

诱人的想法：MCU 提供时钟，想单步就少发几个脉冲——off-chip 时钟门控，绕开所有 ICG 毛刺问题。

**不要这么做**，因为：一旦主时钟停住，FPGA 里的 **SPI 从机也停了**，你就没法再跟它说话；若为了避免这一点而引入第二个"常开时钟域"，就同时引入了 CPU 域 ↔ 调试/RAM 域的 **CDC**，而这正是主文档 §3.1 选"冻结"而非"门控"要躲开的东西。

**正确做法**：FPGA 用自己的晶振/分频自由运行；单步仍然靠 `dbg_stall`。

**合理的例外**：把 MCU 当**可调频率时钟源**，用于 bring-up 和 fmax 探测——从 1MHz 开始，逐步提频，找出真实上限，同时用 `mclk` 测试点回读验证。此时时钟在调试期间**连续运行**，单步依然走 stall。RP2040 的 GPIO21 可输出固定分频的 `clk_sys`（无抖动）；可调频率要靠 PIO，会有抖动，只适合 bring-up 不适合长期跑。

### 6.2 JTAG 冲突

Tang Nano 20K 板载 BL616 已经占用了 FPGA 的 JTAG/配置通路（`openFPGALoader` 就走它）。如果新 MCU 也去驱动 JTAG 做烧写，**两者会打架**。建议明确分工：

- **BL616**：继续负责 bitstream 烧写（保持现状）；
- **新 MCU**：只负责调试链路，不碰 JTAG。

若确实想让 MCU 也能烧写，必须先查原理图确认 FPGA 的 JTAG 引脚是否引到排针、以及是否能与 BL616 隔离，否则会得到一个"时好时坏"的烧写流程。

---

## 7. 性能真相：MicroPython 的边界

这是决定方案成败的一点。

| 层 | 用什么写 | 原因 |
|----|---------|------|
| 命令行/脚本/策略/格式化 | **MicroPython** | 迭代快、可 REPL、可 `import` |
| SPI 批量收发 | **C 级 API**：`machine.SPI.write_readinto` + 大缓冲 | 单次 Python 调用开销约 10–50µs，必须用大块摊薄 |
| 并行/PIO 链路 | **PIO + DMA**（RP2040） | MicroPython 循环绝对达不到；PIO 可脱离 CPU 自主搬运 |
| 热路径（如逐字节解帧） | `@micropython.viper` / `@micropython.native` | 比解释执行快数倍 |

**最关键的推论：单步绝不能"一步一次 MCU 往返"。**

一次 MCU 往返（SPI 事务 + Python 开销）保守估计 50–500µs；UART 从 PC 来一次约 1ms。所以"MCU 中介"把单步从 1ms 降到 0.2ms，**量变但不质变**。真正的解法是**把步进引擎放进 FPGA，让一条命令干很多步**：

```
STEP_CTRL + STEP_COUNT + STEP_COND
  粒度：cycle / micro / inst
  条件：无（走 N 步） | 直到 PC==X | 直到对 Y 写入 | 直到 mpc==0
  命中 → 置 bp_hit，拉 IRQ 引脚通知 MCU
```

这样 `step_micro(1000)` 或 `run_until(addr)` 是**一次命令、FPGA 内部走完**，MCU 只在命中时被中断唤醒（用 `machine.Pin.irq`，别轮询）。单步调试的交互体验由此才真正可用。

同理：**trace 环形缓冲必须建在 FPGA**，MCU 只负责"事后导出 + 用符号表还原"。否则"记录跑飞前 N 步"根本无从谈起。

---

## 8. 调试体验与无人值守测试（MCU 的隐藏价值）

换成 MCU 之后，调试台本可以从"PC 上的 Python 脚本"下沉到"目标旁边的 MicroPython 模块"：

```python
# 在 MCU 的 REPL 里
import mrdb
m = mrdb.DM()
m.halt()
m.mc_load("mcode_init.hex")      # 热更新微码
m.mem_load("gpio_blink.hex", 0)  # 热更新程序
m.set_pc(0)
m.run_until(0x40)
print(m.regs())                   # 一次扫 r0-r15 + PC/mpc/opcode
m.mem_dump(0x1000, 256)
```

进一步，把整条工具链收进板子里做**无人值守回归**：

```
MCU 持有: 多份微码镜像 + 多份程序 hex + 期望结果
循环:     下载 → 复位 → run_until/断点 → dump → 比对 → 记录到 SD
结果:     上电即自测，只把 PASS/FAIL 摘要经 USB/WiFi 报出
```

对一个正在频繁改微码和指令集的 CPU 项目，这比"每次人肉跑一遍"有价值得多。而且 MCU 还能顺手做几件 PC 做不了的事：

- 直接驱动 `exti[4:0]` 做**确定性中断时序测试**；
- 读回 `gpio` 输出做**行为断言**；
- 用 `mclk` 测试点做**频率计**，配合 §6.1 的变频做 fmax 扫描；
- 在外部信号上做**交叉触发**（比如"某个引脚一拉高就停 CPU"）。

---

## 9. 与纯 UART 方案的对比

| 维度 | 纯 UART（主文档） | MCU 中介 |
|------|------------------|---------|
| FPGA RTL 量 | 大（含帧/CRC/命令状态机） | **小**（薄寄存器 + FIFO + SPI 从机） |
| 时序压力 | 较大 | **小** ✅ 对你 fmax 有实质帮助 |
| 吞吐 | ~0.3 MB/s | ~2.5–3 MB/s（SPI）/ 更高（并行）✅ |
| 单步延迟 | ~1ms/步 | ~0.2ms/步（但见 §7，靠 FPGA 自治步进才是关键） |
| 脱离 PC | ❌ | ✅ REPL / SD / 无人值守 |
| 外部激励与测量 | ❌ | ✅ exti / gpio / 频率计 |
| 额外成本 | 无 | 一块 MCU + 连线 + 固件工具链 |
| 新增故障面 | 无 | MCU 固件 bug、链路失步、CDC |
| 需要写的代码 | Verilog 为主 | Verilog + MicroPython 双份 |

**建议的决策路径：**

- 若你只想先拿到"停机 / 读寄存器 / 逐微码步"，且不想引入第二块板子 → 先按主文档的纯 UART 方案做 P0–P3，**但把 FPGA 侧接口设计成通用寄存器+FIFO 形式，链路层可替换**（见下条），以后平滑升级。
- 若你在意 fmax 余量、trace 导出速度、无人值守回归 → **直接上 MCU 中介**，值得多花的那点功夫。

**两全的做法（推荐）**：FPGA 侧只实现**调试寄存器 + TX/RX FIFO + 一个可替换的链路从机**。下面挂 UART 还是 SPI 由综合开关决定，仿真后端挂 FIFO。这样一份 FPGA 逻辑同时支持三种后端：

```
        ┌── dbg_uart   (纯 UART 直连 PC)
寄存器 ─┼── dbg_spi    (MCU 中介)
 +FIFO  └── dbg_sim    (iverilog + VPI FIFO)
```

主机侧（PC 的 `mrdb` CLI 或 MCU 的 MicroPython 模块）共用同一套命令语义，仿真里验过的行为在板上成立。

---

## 10. 落地顺序

| 阶段 | 内容 |
|------|------|
| M0 | FPGA 侧 `dbg_link`（SPI 从机 + 命令寄存器 + 双 FIFO）+ `dbg_core`（stall/step/bp，来自主文档 P1–P3）；先用 iverilog 里写的 Verilog SPI 主机做自测 |
| M1 | RP2040 打通 SPI 链路，MicroPython 实现寄存器读写 / halt / 单步 / 寄存器扫描 |
| M2 | 批量路径：`TX/RX_FIFO` + 程序 hex 下载（这是第一个"不重综合"的收益） |
| M3 | 微码 `mcode_ram` 可写 + 微码流式下载（第二个大收益） |
| M4 | FPGA 自治步进引擎 + `run_until` + 断点 IRQ 引脚 |
| M5 | trace 环形缓冲 + 导出 + 符号表还原 |
| M6 | MCU 侧无人值守回归 + exti 激励 + fmax 扫描 |

M0 可以和主文档的 P0–P3 合并做——**FPGA 侧的逻辑基本是同一份，只是链路从机不同。**

---

## 11. 一句话总结

> MCU 中介的价值不在"把 UART 换成 SPI"，而在于**把不需要周期精确的一切搬到 MicroPython，把需要周期精确的最小集留在 FPGA**。它顺带解决了你的时序余量、trace 吞吐和无人值守回归三个问题。唯一要守住的红线：**实时停机/单步和断点比较必须在 FPGA 里；步进必须是 FPGA 自治的，不能让每一步都过一次 MCU 往返。**
