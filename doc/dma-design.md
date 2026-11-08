# MyRISC-32 DMA 设计计划

> 目标：用「CPU 写一组寄存器 → 启动 → DMA 自己搬 → 搬完触发中断」的方式，把一个
> 波形数组从内存搬到 GPIO，**CPU 在搬运期间去干别的事**。
>
> 状态（滚动更新；最后核对 `1c6dd61`）：
>
> | 阶段 | 状态 | 证据 / 还差什么 |
> |---|---|---|
> | **P0** 内存图搬迁 | ✅ `bcb8292` | RAM 低区（block0 16K + data1-4）+ 高 32K MMIO；10 套 autotest 全绿 |
> | **P0.1** data1-4 加深 4K→8K（2026-10-17） | ✅ | RAM 由 32K 变 **48K**（`0x0000-0xBFFF`），BSRAM 仍是 24 块（4K 深度时每块只用一半，8K 才装满，见 §3.4）；地址见 §3.1 |
> | **P1** 北桥 2 主 10 从 + OWN/PERR | ✅ `02b15ba`→`1c6dd61` | `north_bridge_v2.v` + 新增 `bus_ctrl_reg.v`；`owner_tb.v` 35 项全绿 |
> | **P2** DMA 引擎本体 | ✅ 且**已接进 soc** | `dma_ctrl.v`（0 BSRAM、368 FF、6.00 拍/次）；`dma_tb.v` 54 项全绿；`soc_v2.v` 里 CPU 侧从机口与设备侧主机口都已接线 |
> | **P3** 中断 + 流控 + 端到端 | ⬜ 未做 | `dma_ctrl` 还没有 `dreq`/`pace` 输入；外设直通**名义可行、节拍未接**（§7.9）。已实测：整块 ≤2047 B 可用、超了静默丢、分块等 `tx_empty` 可全送达（§7.9.2） |
> | **P4** 收尾（Q6/Q8…） | ⬜ 未做 | `debug_stop` 不冻结 DMA（§7.6），DM 下载镜像时若 DMA 在搬会撕裂 |
> | **P5** 上机性能基线 | ⬜ 未做 | 只在仿真里量过。BSRAM 预算已实测：**29/46**（block0 8 + data1-4 16 + 微码 2 + RF 2 + FIFO 1），见 §3.4 |
>
> 步长是 32 位补码（`-1 = 0xFFFF_FFFF`），所以固定 / 自增 / 倒序 / 跨步采样都只是
> 往 `SRC_INC` / `DST_INC` 里写不同的值。
>
> ⚠ 本文的实现细节已经**按落地情况校正过一次**（§3.2 / §5.2 / §5.4 / §5.5 / §7.7）。
> 与代码不一致时**以代码为准**，并且请顺手把这里改掉——文档说 A、代码是 B 是最误导
> 下一个读代码的人的。
>
> **性能基线（仿真，双方都是实测）**：CPU 版 RAM→GPIO 拷贝 **54 拍/样本**，
> DMA 版 **6 拍/样本 = 9.0x**。CPU 那 54 拍里 40 拍（74%）是取指 —— 见 §9.5。
> **DMA 上机跑通后要在真板上重测一遍**（P5 / §9.5），那是唯一能验证时序余量的地方。
>
> **内存图（§3）已按最终方案改写**：RAM 48K（block0 16K 装 bootcode + 全局量 +
> 栈；data1-4 各 8K 可配所有权，2026-10-17 由 4K 加深），高 32K 是 MMIO。
> 低 32K（block0 + data1 + data2）仍全部落在 `r0` 的 16 位符号扩展立即数范围内，
> 一条指令就能访问；data3/data4 在 `0x8000` 以上，要一个非 0 基址寄存器。
>
> **DMA 对内存和外设一视同仁**：所有权是"每设备端口一位"，所以"DMA 控制外设"、
> 甚至"外设到外设直通"（usart 回显）在架构上不需要任何新逻辑（§0 / §4.2）。
> 唯一需要补的是**请求线 / 流控**（§7.9，Q7）——没有它，外设直通只是名义上可行。
>
> 文中所有"结论"都标注了依据（代码位置或实测数字），凡是我没验证过的一律标
> "待验证"。
>
> 延伸阅读：
> - `agent/握手总线协议.md` —— 本项目总线的正式语义。**动手前必读**，本文 §7 只列
>   容易踩的坑，不重述协议本身。
> - `doc/debug-system-design.md` —— DM 是怎么当第二个总线主机、怎么掐 CPU 时钟的。
>   DMA 是第三个主机，很多约束和 DM 同源。

---

## 0. 目标场景（用验收标准写的）

**主场景：内存 → GPIO 出指定波形**

```
1. CPU 把 114 个 4 字节样本写进 data1（此时 data1 归 CPU）
2. CPU 把 data1 和 GPIO 的所有权交给 DMA（写 OWN 寄存器）
3. CPU 配置 DMA：SRC = data1 基址，DST = GPIO 地址，LEN = 114，宽度 4 字节，
   SRC_INC = +4、DST_INC = 0，然后写 CTL 启动
4. CPU 去干别的（跑一个计数循环）
5. DMA 搬完 → 置 done 位 + 触发中断
6. ISR：清 done → 收回所有权 → 继续
```

**同一套寄存器还能做这些**——引擎一行都不用改，只是 SRC / DST / 步长取不同的值：

| 用法 | SRC / `SRC_INC` | DST / `DST_INC` |
|---|---|---|
| 波形输出 | data1 / `+4` | GPIO / `0` |
| memcpy | data1 / `+4` | data2 / `+4` |
| 倒序 / 跨步采样 | data1 / `-4` 或 `+3` | data2 / `+4` 或 `+1` |
| 收包：外设 → 内存 | usart1 RX 寄存器 / `0` | data1 / `+1` |
| 发包：内存 → 外设 | data1 / `+1` | usart1 TX 寄存器 / `0` |
| **外设直通：USART 回显 / 桥接** | usart1 RX 寄存器 / `0` | usart1 TX 寄存器 / `0` |

**"允许 DMA 控制外设"在架构上不需要新逻辑**：DMA 本来就是通用总线主机，SRC/DST
是任意 32 位地址，"谁能当源、谁能当目标"只由**所有权白名单**决定（§4.2）。真正
需要补的是两件事：

1. **白名单里给外设留位**——每个设备端口一位 owner，外设也一样（§4.2 / §5.1）；
2. **给有节拍的外设加请求线 / 流控**（§7.9）。没有它，"外设到外设"只是名义上
   可行：DMA 会以总线速度猛读猛写，直接把 usart 的 FIFO 冲垮、或者读到还没到的
   旧数据。这一层是 Q7。

**验收标准（三条，缺一不可）**：

| # | 判据 | 怎么测 |
|---|---|---|
| A | 功能对：GPIO 上出现 114 个样本的正确序列 | 仿真里记 GPIO 写事件序列，与 data1 内容逐字比对 |
| B | **并发真**：搬运期间 CPU 的计数循环拍数与不启动 DMA 时**完全相同** | 同一程序跑两组，比较计数器值（§9.2） |
| C | 失败不卡死：CPU 访问 DMA 拥有的设备时**不能永久死等** | 违规测试（§9.3） |

判据 B 是这个设计的灵魂。如果做不到 B，那"把内存切成多个独立设备"就白切了。

---

## 1. 已定的决策（本文的前提）

这些是设计讨论里已经定下来的，下面的方案都建立在其上；要改的话先说，因为改一条
会连带动好几节。

| # | 决策 | 理由 |
|---|---|---|
| D1 | 内存 = **多块真 RAM**（各自独立的 BSRAM 例化，不是一块 RAM 切几个逻辑口） | 只有物理分开，CPU 和 DMA 才可能真并行（判据 B） |
| D2 | RAM 48K：block0 = 16K，data1-4 各 8K（`0x0000-0xBFFF`）；高 32K 是 MMIO | 用户指定。低 32K 仍是 `r0` 直连区（block0 16K + data1 8K + data2 8K 正好占满）；data3/data4 落在 `0x8000` 以上，访问要用基址寄存器（§3.1） |
| D3 | block0 = bootcode + 全局量 + 栈，**硬连线归 CPU**；data1-4 可配置归 DMA | bootcode 与 DMA 区结构隔离，白名单不依赖配置；栈也因此永远不归 DMA |
| D4 | MMIO 在 `0xFFFF_8000-0xFFFF_FFFF`（顶端 32K） | 用户指定。这样 `r0` 当基址 + 负立即数就能直接够到外设 |
| D5 | 所有权是**排他**的：一个设备此刻只能归 CPU 或 DMA | 排他 → 设备端口只需 2:1 mux → **不需要仲裁器**（§2.2） |
| D6 | 所有权由**北桥上的寄存器**配置，CPU 写 | 用户指定 |
| D7 | 所有权模型同时充当 DMA 的**地址白名单** | DMA 物理上够不到 bootcode / 中断控制器 / 自己的寄存器 |
| D8 | **外设和内存一样可以被 DMA 拥有**（usart1、gpio；以后新增外设同理） | 用户指定。DMA 是通用总线主机，"控制外设"只是白名单里给位 |
| D9 | **允许外设到外设直通**（例：usart RX → usart TX） | 用户指定。引擎不需要改动，但要有请求线/流控才真正可用（§7.9） |

### 还没定、但会挡路的（§11 汇总）

| # | 待定 | 影响的阶段 |
|---|---|---|
| Q3 | 违规响应：返回错误事务 + 粘滞位，还是别的 | P1 |
| Q4 | GPIO 是否加宽（现在只有 1 位） | P2 / 场景 |
| Q5 | 一次性 vs cyclic（自动重装循环输出） | P2 |
| Q7 | **外设请求线 / 流控**（外设直通和 usart 收发的必需品） | P2 / P3 |
| Q6 | `debug_stop` 要不要冻结 DMA | P4 |
| Q8 | DM 的白名单要不要放开到外设（调试时 dump DMA 寄存器很有用） | P4 |

**已解决的两个**：Q1（C 运行时栈）——D2/D3 下栈就在 block0 里，`sp = 0x4000`
向下生长，`emit.c:506` 从 `lui sp, 0x10` 改成 `lui sp, 0x4` 即可，不再和 MMIO 打架。
Q2（data 块怎么放）——取连续 8K 步进（`0x4000/0x6000/0x8000/0xA000`）。

---

## 2. 总体架构

### 2.1 结构图

```
        主机口 0 (CPU / DM)              主机口 1 (DMA)
              |                              |
    +---------+------------------------------+---------+
    |        北桥：按 own[i] 做设备端口的 2:1 mux        |
    +--+---------+---------+---------+---------+---+---+
       |         |         |         |         |   |
     block0   data1     data2     data3     data4  外设侧
      (16K)    (8K)      (8K)      (8K)      (8K)  intr_ctrl / usart1 /
      恒CPU   own[1]    own[2]    own[3]    own[4] gpio / dma_ctrl / bus_ctrl
                                                  （可归 DMA 的见 §5.1）
```

**内存和外设是同一层"设备端口"**——北桥不区分它们，只按 `own[i]` 选一个主机。
这就是"允许 DMA 控制外设"在硬件上的全部含义：外设只是多几个设备端口而已。

三个主机，但只有**两个主机口**：

- **主机口 0** = CPU 和 DM 共用。soc_v2 现有的 `dbg_stop ? dbg_req_* : cpu_req_*`
  mux（`rtl-design/soc_v2.v:86-90`）原样保留，所以北桥只管两个口，DM 的互斥逻辑
  一行不用改。
- **主机口 1** = DMA 引擎。

### 2.2 为什么不需要仲裁器（本设计的核心结论）

排他所有权保证：**任一时刻，一个设备端口最多被一个主机选中**（`own[i]` 选一个）。
每个设备又是独立的物理 RAM / 独立的从机，所以：

- 没有"两个主机抢同一笔事务"，就没有 grant/优先级/锁存那一套；
- 北桥退化成**纯组合的端口 mux + 每主机各自的回读 mux**，没有新增状态机。

对比一下：如果这几块 RAM 是"一块 RAM 的几个逻辑口"（D1 的旧方案），CPU 访问
block0 与 DMA 访问 data1 仍然争**同一个 BSRAM 口**，就必须额外写一个 RAM 口仲裁器，
而且判据 B 必然不成立。**D1 的全部价值就在这里。**

> ⚠ **唯一会破坏这个结论的操作**：CPU 在 DMA 有事务在飞的时候改写 `own[i]`。
> 端口 mux 是组合的，`own` 一变就会把飞在半路的事务换到另一个主机的应答上。
> 修法见 §7.2。

### 2.3 单口 RAM 的真相，要说清楚

即使有了多块 RAM，下面这些**仍然**是串行的，不要抱幻想：

- CPU 自己的取指和数据访问都走主机口 0，一笔一笔来（本来就是）；
- CPU 访问 data1 而 DMA 也归 data1 → 不可能发生（排他）；
- **CPU 想读 DMA 正在搬的缓冲区 → 做不到，会违规**。要做"边搬边算"只能用
  乒乓：data1 给 DMA 写、data2 给 CPU 读，然后交换所有权 —— 也就是把 §0 那套
  "填 → 交 → 启动 → 完成 → 收回"在缓冲区间轮着做一遍。

所以判据 B 能成立的确切表述是：**CPU 的代码/栈/全局量都在 block0，DMA 在 data1-4
里搬，两者用不同的 RAM，所以互不拖慢。** 这是有条件的并行，不是无条件并行。

> 外设侧另说：gpio 这种单周期从机本来就不占 RAM 口，所以"CPU 跑代码 + DMA 打 GPIO"
> 是彻底并行的；usart 也是独立从机。真正的争用只发生在**同一块 RAM** 上。

---

## 3. 内存图与地址译码

### 3.1 统一规则：RAM 48K（前 32K 直连）+ 高 32K MMIO

| 地址范围 | 内容 | 大小 | 归属 |
|---|---|---|---|
| `0x0000_0000 - 0x0000_3FFF` | **block0**：bootcode + 全局量 + 栈（复位向量在 0x0） | 16K | 恒 CPU |
| `0x0000_4000 - 0x0000_5FFF` | **data1** | 8K | `own[1]` |
| `0x0000_6000 - 0x0000_7FFF` | **data2** | 8K | `own[2]` |
| `0x0000_8000 - 0x0000_9FFF` | **data3** | 8K | `own[3]` |
| `0x0000_A000 - 0x0000_BFFF` | **data4** | 8K | `own[4]` |
| `0x0000_C000 - 0x007F_FFFF` | 未分配（空洞，走 nodev） | ~8M | — |
| **`0x0080_0000 - 0x00FF_FFFF`** | **SDRAM 线性窗口**（字节窗口语义，非对齐可用） | **8M** | ✅ `own[11]` |
| `0x0100_0000 - 0xFFFF_7FFF` | 未分配（**可扩展**，见下） | — | — |
| `0xFFFF_8000 - 0xFFFF_FFFF` | **MMIO** | 32K | 恒 CPU（可归 DMA 的见 §5.1） |

**为什么"低 32K"值钱：不是凑的，是立即数的宽度决定的。**
load/store 的偏移是 **16 位符号扩展**（`instruction_decoder.v:28-32`：
`imm16` 16 位、`simm32 = {{16{imm16[15]}}, imm16}`），所以从 `r0` 出发能直连的
范围正好是 `0x0000_0000-0x0000_7FFF` 和 `0xFFFF_8000-0xFFFF_FFFF`。

> **2026-10-17 把 data1-4 从 4K 加深到 8K 之后：低 32K 正好是
> block0(16K) + data1(8K) + data2(8K)，这三块仍是"一条 load/store 直接够到"；
> data3/data4 落在 `0x8000` 以上，访问要先装一个基址寄存器
> （`lui r6, 0x8` / `lui r6, 0xA`）。**

```asm
lw  r4, 0x1234(r0)      ; 读 RAM（block0/data1/data2 都在这个 ±32K 窗口内）
sw  r4, -0x800(r0)      ; 写 GPIO（0xFFFF_F800）
li  r5, -0x800          ; li 展开成 addi r, r0, imm16，±32K 直接可用
lui r6, 0x8             ; r6 = 0x0000_8000（data3 基址；0xA000 = lui r6, 0xA）
lw  r4, 0x100(r6)       ; 读 data3[0x100]
```

几条容易搞错的编码细节（都核过代码，别按 RISC-V 的直觉套）：

- **`lw` 和 `sw` 的立即数位域不是同一套**：`lw` 用 `instr[31:16]`（微码
  `calc_data_offset_rs2` → `imm_use_rs2`）；`sw` 用 `{instr[11:8], instr[31:20]}`
  （微码 `calc_data_offset_rdr` → `imm_use_rdr`）。范围一样（都 16 位符号扩展），
  但 `[11:8]` 在 `lw` 里是目标寄存器、在 `sw` 里是立即数高位。
- **`addi` 族也是 16 位立即数**（`i_exec` 用 `imm_use_rs2`），所以 `li r, -0x800`
  直接可用，不需要 `lui`。汇编器侧 `parser.c:258/276` 的 `encode_i_type` /
  `encode_sw_type` 也确实收 `int16_t`。
- **分支也是 16 位 PC 相对**（`imm_use_rdr`），比 RISC-V 的 ±4K 宽。

**"直连区"不是上限，只是 `r0` 基址的边界。** `0xC000` 往上还有近 8M 空洞，
放 RAM、放第二块 MMIO 窗口、放外部存储映射，都只是译码表加一行 + 改一下
RAM 例化的 `AW`，**不动任何结构**——data3/data4 就是这么加的（唯一代价是软件
要用基址寄存器，见上）。真正限制是否加深的是 BSRAM 密度，见 §3.4。

### 3.2 MMIO 内部布局（外设集中在顶端）

| 地址 | 设备 | 偏移（`sw/lw` 立即数） | 槽号 `addr[14:10]` | 原地址 |
|---|---|---|---|---|
| `0xFFFF_F000 - 0xFFFF_F3FF` | `intr_ctrl` | `-0x1000` | 28 | `0x1_0000` |
| `0xFFFF_F400 - 0xFFFF_F7FF` | `usart1` | `-0x0C00` | 29 | `0x1_0400` |
| `0xFFFF_F800 - 0xFFFF_FBFF` | `gpio` | `-0x0800` | 30 | `0x1_0800` |
| `0xFFFF_FC00 - 0xFFFF_FC3F` | **DMA 引擎 + 总线控制** | `-0x0400` | 31 | 新增 |
| `0xFFFF_E800 - 0xFFFF_E8FF` | **SDRAM 配置口**（REF_PERIOD/REF_FORCE/STATUS/REF_DONE） | `-0x1800` | 26 | 已落地 |
| `0xFFFF_E000 - 0xFFFF_E003` | 周期计数器（**建议加**，§9.5 方案 B） | `-0x2000` | 24 | 新增 |
| 其余 | 预留 | — | — | — |

子译码用 **`addr[14:10]`（5 位 = 32 槽 × 1K = 32K）**。

> ⚠ **不能只用 `addr[13:10]`**（本节初稿就是这么写的，已改）。4 位会丢掉 `addr[14]`，
> 于是 `0xFFFF_B000` 和 `0xFFFF_F000` 的 `addr[13:10]` **都是 12** → 前者会别名到
> `intr_ctrl`。这正是 §3.3 要防的那种镜像，只是被译码宽松自己引进来的。
> 顺带：新加的周期计数器在 `0xFFFF_E000`，它和 `intr_ctrl` 只差 `addr[12]` ——
> 5 位槽号天然区分得开，不需要额外补位。

```verilog
// rtl-design/north_bridge_v2.v 的实际写法（已落地）
localparam [4:0] MS_INTR  = 5'd28,   // 0xFFFF_F000
                 MS_USART = 5'd29,   // 0xFFFF_F400
                 MS_GPIO  = 5'd30,   // 0xFFFF_F800
                 MS_CTL   = 5'd31,   // 0xFFFF_FC00 / 0xFFFF_FC20
                 MS_TIMER = 5'd27;   // 0xFFFF_EC00（timers，2 通道）

wire mmio_sel = (req_addr[31:16] == 16'hFFFF) && req_addr[15];
wire [4:0] mslot = req_addr[14:10];
// 三个外设各占一个槽；MS_CTL 再用 addr[5] 分成两个设备：
//   addr[5]=0 → dma_ctrl(8)    0xFFFF_FC00-0xFFFF_FC1F
//   addr[5]=1 → bus_ctrl_reg(9) 0xFFFF_FC20-0xFFFF_FC3F
```

外设刻意贴着窗顶放（`-0x1000` 起），**不贴着 `-0x8000` 的立即数极限**——留余量，
也不容易和"未分配/未译码"的判断混淆。

### 3.3 强制性的译码收紧（新图下比旧图更关键）

老图里 `mem_sel = req_addr[31:16] == 0` 能用，是因为老 RAM 是 64K 正好填满那一段。
新图下每块 RAM 都只覆盖一小段，而 **RAM 实例会忽略自己用不到的高位地址**，所以
译码不精确就会镜像：

- `block0` 是 16K → `blk0_sel = (req_addr[31:14] == 0)`，实例 `AW=12`；
- `data1-4` 各 **8K** → `(req_addr[31:14] == 1)` 选 data1/2、`== 2` 选 data3/4，
  再用 `req_addr[13]` 分块内/块间，实例 `AW=11`；
- MMIO 必须是 `(req_addr[31:16]==16'hFFFF) && req_addr[15]`；
- **其余一律走未译码**（现有的 `default: done=1, ready=1, rdata=0`）。

漏掉任何一条，`0xA000` 就可能悄悄镜像进 data1；而 `0xC000` 起是空洞，必须保持
未译码（DM 靠这个把"读 0"和"这里没东西"分开，见 §7.7）。

### 3.4 每块 RAM 的参数（✅ 已落地，含 2026-10-17 加深）

```verilog
// rtl-design/soc_v2.v 的实际写法（实例名与本节初稿不同，见下）
ram_win_adapter #(.AW(12), .INIT(1)) mem (.clk(clk), ...);  // 4096 字 = 16K，唯一载入程序镜像
ram_win_adapter #(.AW(11)) d1 (...);   // 2048 字 = 8K，data1-4 各一份
ram_win_adapter #(.AW(11)) d2 (...);
ram_win_adapter #(.AW(11)) d3 (...);
ram_win_adapter #(.AW(11)) d4 (...);
```

> ⚠ 例化名初稿写的是 `mem0`/`mem1..mem4`，落地时改成了 **`mem`（block0）+
> `d1`..`d4`**，理由见 §5.5。`INIT(1)` 是新增的参数：5 块 RAM 同时综合，程序
> 镜像只能进 block0（否则 data1-4 会去读同一个 hex 文件）。

**BSRAM 预算（实测，不是估算）**：`pico_dbg_pnr.json`（2026-10-17）里 29 个
BSRAM 实例按层次拆开是：

| 内存 | 深度/宽度 | 每块用量 | 块数 |
|---|---|---|---|
| block0 16K | 4096 字 × 32 位，字节写 | 4096×4 = 16 Kbit（满） | **8** |
| data1-4 各 8K | 2048 字 × 32 位，字节写 | 2048×9 = 18 Kbit（满） | 每块 **4**，共 **16** |
| 微码 ROM | — | — | 2 |
| 寄存器堆 `cu.rf` | SDP 36 位 | — | 2 |
| UART FIFO | DP 9/9 位 | — | 1 |
| **合计** | | | **29 / 46** |

**为什么必须做成 8K 深**：字节写使能（`sb`）要求 32 位字拆成 **4 个独立写组**，
而 Gowin BSRAM 原语只有**一根 WRE**（`cells_sim.v` 里 `SP/SPX9/SDP/DP` 都如此）、
数据宽度表里又没有 8（只有 1/2/4/9/18/36，字节通道最小 9 位）。于是：

- **1024 字深（4K）**：每块只能 `1024×9 = 9 Kbit`，**半块浪费**，4 块/4K；
- **2048 字深（8K）**：每块 `2048×9 = 18 Kbit`，**满块**，4 块/8K。

所以 4K→8K 加深是"**同样的 16 块，容量从 16K 翻到 32K**"，BSRAM 占用一块都不涨。
（这条以前在本节写成"data1-4 各 4K = 2 块，合计 16 块"，与实测不符，已按实测改正；
第一版实现确实按那个错误预算写的，实测多花了 8 块。）

### 3.5 软件侧连带改动（P0 的清单）—— ✅ 已全部落地 `bcb8292`

> 除了"各 tb 的清零循环"那一行是按实际情况调整的（见 §12 的说明），其余都按
> 本表执行了。`legacy/usart/*.c` 那几处改了但**C 流程没有重跑**。

| 文件 | 改动 |
|---|---|
| `tops/blinky/gpio_blink.s:16-17` | `lui r10, 0x10` + `addi r10, r10, 0x800` **两条全删**，直接 `sw r1, -0x800(r0)` |
| `tops/dbg/prog/blink_2x.s:22-23` | 同上 |
| `tops/blinky/pico_top.v:5`、`tops/dbg/pico_dbg_top.v:13` | 注释里的 `0x0001_0800` → `0xFFFF_F800`（偏移 `-0x800`） |
| `legacy/usart/*.c`（3 个文件） | `0x10400` → `-0x0C00` 形式的基址 |
| `doc/assembly_syntax.md:437` | "外设基址 0x10000" → 顶端负偏移 |
| `tools/cproc-qbe-cc/qbe-1.2/myrisc32/emit.c:506` | 栈顶 `lui sp, 0x10` → `lui sp, 0x4`（sp = 0x4000） |
| 各 tb 的 `for (k=0;k<16384;...)` 清零循环 | 4096 + 4×1024，且要按块分派到 5 个实例（2026-10-17 加深后 data1-4 是 2048 字） |
| `tops/dbg/dbg.v:73` `RAM_LIMIT` | 见 §7.7 |

**建议在每个 .s / 头文件里定义一组"负偏移常量"**，别在 C 里写 `0xFFFFF800` 这种
大无符号常量：

```asm
.equ GPIO,   -0x800
.equ USART1, -0x0C00
sw   r1, GPIO(r0)
```

**tb 层次路径的改动是 P0 最大的一块工作量**。现在所有 tb 都写死
`soc.mem.ram.mem[字地址]`（例如 `test-instr/autotest/mem_tb.v:105`、`tb.v` 里的
`ramb()`）。五块 RAM 之后必须按块分派，例如：

```verilog
// 建议在每个 tb 里放一份（不要放 rtl-design，tb 专用）
function [31:0] memw;
   input [31:0] a;                       // 字节地址
   begin
      if (a[31:14] == 18'h0)        memw = soc.block0.ram.mem[a[13:2]];  // 16K
      else if (a[31:15] == 17'h0)   memw = soc.dat[a[13:12]].ram.mem[a[11:2]];
      else                          memw = 32'h0;                        // 外设/未译码
   end
endfunction
```

**恰好 10 个文件**（`grep -rl "soc\.mem\.ram\.mem" test-instr/autotest/ tbs/ --include=*.v`）：

```
test-instr/autotest/{tb,mem_tb,br_tb,jmp_tb,muldiv_tb,intr_cpu_tb,jal-tb}.v
tbs/cputb-remote.v   tbs/dbg-tb.v   tbs/debugger-v2/tb.v
```

> `ram_win_tb.v` / `run_ramwin.sh` **不在**这个列表里：它测的是 `wide_ram` +
> `ram_win_adapter` **本体**，不碰 soc，所以只要把 `AW` 从 14 改成 10（或参数化）
> 即可，层次路径不用动。

---

## 4. 寄存器定义

### 4.1 DMA 引擎寄存器（基址 `0xFFFF_FC00`，即偏移 `-0x400`）

| 偏移 | 名字 | 位 | 语义 | 复位值 |
|---|---|---|---|---|
| `+0x00` | `SRC` | `[31:0]` | 源基址（**字节**地址，第一次读的就是它） | 0 |
| `+0x04` | `DST` | `[31:0]` | 目标基址（字节地址，第一次写的就是它） | 0 |
| `+0x08` | `LEN` | `[31:0]` | 传输**次数**（不是字节数） | 0 |
| `+0x0C` | `CTL` | `[0]` | `en`：写 1 启动；写 0 中止 | 0 |
| | | `[1]` | `irq_en`：完成时是否拉中断 | 0 |
| | | `[2]` | `cyclic`：一轮结束自动重装（Q5） | 0 |
| | | `[4:3]` | `width`：0=1B，1=2B，2=4B | 0 |
| | | `[5]` | `pace`：1 = 每笔传输**前**等 `dreq` 有效（Q7 / §7.9） | 0 |
| | | `[7:6]` | 保留，读 0 | 0 |
| `+0x10` | `STAT` | `[0]` | `busy`（只读） | 0 |
| | | `[1]` | `done`（**W1C**，写 1 清） | 0 |
| | | `[2]` | `err`（**W1C**，被总线拒绝时置） | 0 |
| | | `[3]` | `err_kind`（只读）：0=DMA 被总线拒绝 | 0 |
| `+0x14` | `SRC_INC` | `[31:0]` | 每次传输后加到 `SRC` 上的**补码**步长（字节） | 0 |
| `+0x18` | `DST_INC` | `[31:0]` | 同上，加到 `DST` 上 | 0 |
| `+0x1C` | `CNT` | `[31:0]` | **当前 RTL 实现**：只读，已完成的传输次数（= 内部 `cur_cnt`）。运行期可读（寄存器口恒归 CPU），用于"中止后算已搬多少 / 续跑"与公平性观察。**写 `CTL` 启动任意一笔即清零（含 `LEN=0` 的空搬运）**，所以可以用一次空搬运把进度归零。⚠ **末笔完成后不自增**：`LEN=10` 全搬完读回 `9`，判断是否完成请用 `STAT[1].done`；写 `+0x1C` 被忽略 | 0 |
| ~~`+0x1C`~~ | ~~`DREQ`~~ | `[3:0]` | ⚠ **规划字段，RTL 未实现**（Q7 流控，`pace=1` 时才用）。它和上面 `CNT` **抢同一个槽**：将来实现 `DREQ` 必须重新分配偏移（8 个字的控制块已铺满，只能扩块或挪走一个） | — |

**步长编码（32 位补码，`addr <= addr + INC`）**

这是整套"自定义效果"的来源。补码让"最高位为 1 就是往低地址走"变成加法的
自然结论，**不需要方向位、不需要条件加减**——硬件代价就是两个 32 位加法器。

| `INC` | 效果 |
|---|---|
| `0x0000_0000` | 地址不动 → 打固定外设（GPIO 波形输出） |
| `0x0000_0004` | 每次 +4 → 顺序搬字 |
| `0x0000_0003` | 每次 +3 → 每 3 字节采样一次 |
| `0xFFFF_FFFF` | 每次 −1 → 倒序 |
| `0xFFFF_FFFC` | 每次 −4 → 倒序搬字 |

**步长与宽度互相独立**：`width` 决定"每次访问/写几个字节"，步长决定"下次从哪开始"。
所以 `width=1, SRC_INC=3, DST_INC=1` 就是"每 3 字节取 1 字节，写成连续字节流"。

> 早期版本把步长做成 CTL 的两个 1 位开关（`[5]`/`[6]`：固定 / 每次 +width）。
> 改成两个 32 位寄存器之后那两个位被释放，`INC=0` 自然就是"固定"，
> 所以不需要额外的使能位。

**不检查对齐全**：通用步长下"对齐"本身就没有定义（`width=4` + `INC=6` 的第一笔
对齐、第二笔必然不对齐），而且 `ram_win_adapter` 的窗口语义本来就保证非对齐正确。
早期版本有个"启动时查对齐全、不齐就报 `err`"的检查，**已删除**——它只看第一笔的
地址，后面的地址它管不着，属于给假安全感，还会挡住上面那种合法用法。

**约定要写死在文档和 tb 里**：

- `LEN` 是**次数**，不是 "次数-1"。`LEN=114` 就是搬 114 次，`LEN=0` 是空操作
  （立即置 done，不产生任何总线事务）。
- 写 `CTL.en=1` 是**启动**。引擎在 `busy` 期间忽略对 `CTL` 的写（或只接受 `en=0`
  中止）——**不要让一次写触及两件事**，否则软件没法原子地"改参数并重启"。
- `done` / `err` 是 **sticky + W1C**。理由见 §7.4。
- 复位后所有权全归 CPU（§7.5），`STAT.done` 的复位值是 0（不是"已完成"）。

### 4.2 总线控制寄存器（基址 `0xFFFF_FC20`，即偏移 `-0x3E0`）

**`OWN` 是一个"每设备端口一位"的向量**——位号就是 §5.1 的设备号。内存和外设
在这一点上**完全平等**，这正是"允许 DMA 控制外设"的实现方式：外设只是多几个
可以写 1 的位。

| 偏移 | 名字 | 位 | 语义 | 可写 |
|---|---|---|---|---|
| `+0x00` | `OWN` | `[0]` | block0（16K bootcode + 栈） | ❌ 恒 0 |
| | | `[1]` | data1 | ✅ |
| | | `[2]` | data2 | ✅ |
| | | `[3]` | data3 | ✅ |
| | | `[4]` | data4 | ✅ |
| | | `[5]` | intr_ctrl | ❌ 恒 0 |
| | | `[6]` | **usart1** | ✅ ← 外设也能归 DMA |
| | | `[7]` | **gpio** | ✅ |
| | | `[8]` | dma_ctrl | ❌（DMA 不能改自己） |
| | | `[9]` | bus_ctrl_reg | ❌（DMA 不能改所有权） |
| | | `[10]` | timers | ❌（DMA 不该碰时基） |
| | | `[11]` | **SDRAM 数据窗口** | ✅ ← 块搬运 |
| | | `[12]` | SDRAM 配置口 | ❌（DMA 改 REF_PERIOD = 静默毁掉整片刷新） |
| | | `[15:13]` | 保留，读 0 | ❌ |
| `+0x04` | `PERR` | `[3:0]` | 最近一次违规的设备号（0-12，见 §5.1） | 只读 |
| | | `[4]` | 违规方是 DMA | 只读 |
| | | `[5]` | 违规方是 CPU/DM | 只读 |
| | | `[6]` | 违规的是内存设备（否则是外设） | 只读 |
| | | `[15]` | `valid`：至少发生过一次违规（**W1C**） | W1C |

**可写位由一张表决定**（`rtl-design/bus_ctrl_reg.v` 里一条 `localparam` 掩码），
不是散在各处的硬编码。新增一个可归 DMA 的外设 = 该表加一位。

**三条刻意的"恒 0"**，各有理由：

| 恒 CPU | 理由 |
|---|---|
| block0 | bootcode + 栈永远不能被 DMA 碰。这让"栈不归 DMA"变成结构性保证，不靠软件自律 |
| intr_ctrl | 否则 DMA 能改 ISR 向量表、甚至凭空触发中断 |
| dma_ctrl / bus_ctrl_reg | 否则 DMA 能改自己的 SRC/DST、或者临时给自己加权 —— 越权不可回收 |
| SDRAM 配置口 | 否则一处杂散描述符就能把 `REF_PERIOD` 改大 → 刷新变稀 → **整片 8MB 静默烂掉** |

**其余外设的取舍**：`usart1` 给 DMA 是为了收发和直通（§0）；将来新增的外设默认
**不可归 DMA**，要放开就在那张表里加位——这是一个需要明确决定（并写测试）的动作。

`OWN` 的复位值 = **全 0（全归 CPU）**。这是一个安全缺省：上电后 CPU 能碰所有东西，
要并行必须显式配置。反过来（默认给 DMA）会让上电就进违规。

---

## 5. 模块划分

### 5.1 设备端口编号（`perr_dev` 和 tb 里都用这套）

| 号 | 设备 | 地址 | 可否归 DMA |
|---|---|---|---|
| 0 | **block0**（16K bootcode + 全局量 + 栈） | `0x0000_0000` | ❌ 恒 CPU |
| 1 | **data1** | `0x0000_4000` | ✅ `own[1]` |
| 2 | **data2** | `0x0000_5000` | ✅ `own[2]` |
| 3 | **data3** | `0x0000_6000` | ✅ `own[3]` |
| 4 | **data4** | `0x0000_7000` | ✅ `own[4]` |
| 5 | `intr_ctrl` | `0xFFFF_F000` | ❌ |
| 6 | **`usart1`** | `0xFFFF_F400` | ✅ `own[6]` ← 收发 / 直通 |
| 7 | **`gpio`** | `0xFFFF_F800` | ✅ `own[7]` |
| 8 | `dma_ctrl` | `0xFFFF_FC00` | ❌（DMA 不能改自己） |
| 9 | `bus_ctrl_reg` | `0xFFFF_FC20` | ❌（DMA 不能改所有权） |
| 10 | **`timers`**（2 通道共用一个端口；计数输入取 GPIO 的 IDR 反相） | `0xFFFF_EC00` | ❌（DMA 不该碰 CPU 的时基） |
| 11 | **SDRAM 数据窗口**（8MB，字节窗口语义：非对齐由设备侧保证） | `0x0080_0000` | ✅ `own[11]` ← 块搬运 |
| 12 | SDRAM 配置口（REF_PERIOD / REF_FORCE / STATUS / REF_DONE） | `0xFFFF_E800` | ❌（见 §4.2 的理由） |

**内存和外设在这里是同一张表**——这就是"外设可以被 DMA 控制"的全部含义。
`perr_dev` 是 4 位，够到 15 个设备（现用 0-12）。

> ⚠ 设备 10（timers）是**后加的**，也因此暴露过一处结构性代价：北桥的端口
> 列表是写死的 `d0_*..d10_*`，加一个设备要同时改端口列表 / `N_DEV` / `own_eff` /
> 端口↔数组的六条拼接 / `owner_tb.v`。所以"要两个定时器"没有做成两个设备，
> 而是做成**一个设备里两个通道**（下一行那两个地址在同一个端口后面）。
> 详见 `devices/timers/hsbus_timer_pair.v` 的文件头。

### 5.2 新增 `rtl-design/bus_ctrl_reg.v`

只管 OWN / PERR 两个寄存器。**故意做成独立小模块**，这样它能像
`test-instr/autotest/intr_ctrl_tb.v` 那样脱离 CPU 单独测。

```verilog
module bus_ctrl_reg #(parameter data_digits = 32) (
   input             clk, rst,

   // 总线从机口（**完整地址**；本模块自己用 addr[4:2] 精确译码，见下）
   input             req_valid,
   input             req_we,
   input [31:0]      req_addr,
   input [31:0]      req_wdata,
   output reg [31:0] req_rdata,
   output            req_ready,     // 恒 1（单周期从机）
   output            req_done,      // = req_valid

   // 配置输出：给北桥
   output reg [15:0] own,           // 位号 = §5.1 的设备号

   // 违规上报：来自北桥的端口 mux
   input             perr_set,
   input [3:0]       perr_dev,
   input             perr_is_dma,
   input             perr_is_cpu
);
```

要点：

- **`own` 宽度取 16**（位号对齐 `perr_dev` 的 4 位），可写的位由一条
  `localparam OWN_WR_MASK = 16'b0000_0000_1101_1110`（= `0x00DE`：data1-4 的
  bit1-4 + usart1 的 bit6 + gpio 的 bit7）决定，其余位写入被忽略、读回也是 0。
  ⚠ **这张掩码不是"唯一需要改的地方"**（本节初稿这么写，已更正）：北桥的
  `own_eff` 还把恒 CPU 的四个设备（0/5/8/9）**硬连线成 0**。两者是**故意的
  双保险** —— 掩码管"哪些位可写"，硬连线管"就算位被置 1 也不认"。代价是新增
  一个可归 DMA 的设备要改**两处**（`OWN_WR_MASK` + `own_eff`）；漏了后者会被
  `owner_tb` 的 TC8（`fixed.block0` 那组）抓到。
- 寄存器偏移按 **`addr[4:2]` 精确译码**（+0x00 = OWN、+0x04 = PERR），其余偏移
  视为未实现：**读 0、写忽略**。只用 `addr[2]` 一位的话，`0xFFFF_FC28` 会别名到
  OWN —— 写一个未实现的偏移却悄悄改掉所有权，正是 §3.3 要防的那种松译码。
- `req_done = req_valid` 而不是恒 1：与 `gpio_reg.v:36` 那个 `req_done = 1'b1`
  的写法不同。**新设计的从机一律用 `= req_valid`**，让 done 与事务绑定；`gpio_reg`
  那样的恒 1 只是因为它是幂等寄存器才碰巧安全（见 `gpio_reg.v:26-28`）。
- 写 `OWN` 时**不要**顺手清 `PERR`；两个寄存器各管各的。

### 5.3 新增 `rtl-design/dma_ctrl.v`

```verilog
module dma_ctrl #(
   parameter data_digits = 32,
   parameter data_bytes  = 4
)(
   input             clk, rst,

   // ---- 寄存器从机口（CPU 侧，恒可访问）----
   input             req_valid,
   input             req_we,
   input [31:0]      req_addr,
   input [31:0]      req_wdata,
   output reg [31:0] req_rdata,
   output            req_ready,      // 恒 1
   output            req_done,       // = req_valid

   // ---- 总线主机口（DMA 侧，接北桥主机口 1）----
   output reg        m_req_valid,
   output reg        m_req_we,
   output reg [31:0] m_req_addr,
   output reg [31:0] m_req_wdata,
   output reg [3:0]  m_req_byte_en,
   input             m_req_ready,
   input             m_req_done,
   input [31:0]      m_req_rdata,

   // ---- 中断 ----
   output wire       irq,            // done && irq_en，电平
   input             perr,           // 被北桥拒绝（违规）→ 中止 + 置 err
   output wire       busy,           // 给软件/调试看

   // ---- 流控（Q7 / §7.9）⚠ **这两个端口目前不存在，属 P3** ----
   input             dreq,           // 选中的那个外设的请求（§7.9）
   input [2:0]       dreq_sel        // 由 soc_v2 按 DREQ 寄存器 mux（见 §5.5）
);
```

> **流控还没做**（原计划"v1 可以先接常量 1"）。实际落地的 `dma_ctrl.v` 里
> **根本没有 `dreq` / `dreq_sel` / `pace` 这几个东西**——原型就是全速搬。
> 行为上和"接常量 1"等价，所以别去找那个常量。

> **v1 可以先不做流控**：把 `dreq` 接常量 1（= 永远"就绪"），行为就退化成
> 现在原型的样子（全速搬）。`pace` 位和 `DREQ` 寄存器先留着占位，等 P3 接 usart
> 的时候再实现。**但外设直通必须等到它做完才算真的能用**。

**FSM（正文由你实现，这是骨架和取值）**：

```
                 CTL.en=1 && LEN!=0
   S_IDLE ─────────────────────────────► S_PACE ──(pace=0 或 dreq=1)──► S_RD
     ▲                                     ▲                              │ 发读事务到 SRC
     │                                     │                              ▼
     │                                     │                    (等 m_req_ready → 抬 valid → 等 done)
     │                                     │                              │ 锁存 rdata 到 data_temp
     │                                     │                              ▼
     │                                     │                            S_WR
     │                                     │                              │ 发写事务到 DST
     │                                     │                              ▼
     │                                     │                    (等 m_req_ready → 抬 valid → 等 done)
     │                                     │                              │
     │                                     │                   count+1 == LEN ?
     │                                     └── 否 ◄─────────────────────┤
     │                                        （SRC += SRC_INC，DST += DST_INC）
     │                                                                    └── 是 → S_DONE
     ▼
   S_DONE
     置 STAT.done=1；若 cyclic 则重装指针回 S_PACE，否则回 S_IDLE
```

> `S_PACE` 是 Q7 加的：**每笔传输前**（不是每笔读/写前）等一次 `dreq`。
> `pace=0` 时它只是空转一拍——想省那一拍可以把它并进 `S_RD_RDY`。

**四条硬性要求**：

1. **每个事务都要完整走一遍握手**（`等 ready → 抬 valid → 等 done → 撤 valid`）。
   撤 valid 之后到下一个事务的"等 ready"可以合并，但**相邻两个事务不能重叠**。
2. **`m_req_valid` 必须持有到 `m_req_done`**，和 CPU 的微码一样。中途撤掉会让
   `ram_win_adapter` 的 FSM 卡在半路（`ram_win_adapter.v:134` 是 `S_DONE: if(!req_valid)`）。
3. `perr` 有效 → 立即进 `S_DONE` 并置 `err`，**不要继续搬**。
4. **一笔传输 = 恰好一次读 + 恰好一次写**。外设寄存器常有写副作用（清标志、
   推 FIFO、翻转），多写一次就是 bug。本 FSM 里 `m_req_valid && m_req_we` 只在
   `S_WR_WAIT` 一拍为真，所以是安全的——**但这条性质必须当作契约守住**，
   见 §7.10。

**性能预期（不是目标，是量级）**：4 字节读（`ram_win_adapter` 对齐读 2 拍）+ 4 字节
写 GPIO（单周期从机 1 拍）+ 握手收尾 ≈ **3-4 拍/次**。114 次 ≈ 400 拍 ≈ 27MHz 下 15µs。
（P2 原型实测 6.00 拍/次，见 §10。）

**可选优化（v2，别在 v1 做）**：读下一笔与写这一笔流水起来（预取），能压到 ~2 拍/次。
代价是 FSM 复杂度和"读到一半被中止"的边角。

### 5.4 改造 `rtl-design/north_bridge_v2.v`

这个文件的头注释（`:4-7`）已经写了：**"下一步要把桥做成 M 主 N 从"**。这次就是执行它。

**新端口**：

```verilog
// 主机侧 ×2（原来只有一套 req_*）
//   h0_* = CPU/DM，h1_* = DMA
input             h0_req_valid, h0_req_we;
input [31:0]      h0_req_addr, h0_req_wdata;
input [3:0]       h0_req_byte_en;
output            h0_req_ready, h0_req_done;
output [31:0]     h0_req_rdata;

input             h1_req_valid, h1_req_we;
input [31:0]      h1_req_addr, h1_req_wdata;
input [3:0]       h1_req_byte_en;
output            h1_req_ready, h1_req_done;
output [31:0]     h1_req_rdata;

// 所有权（位号 = §5.1 的设备号）
input [15:0]      own;

// 违规上报（给 bus_ctrl_reg）
output            perr_set;
output [3:0]      perr_dev;
output            perr_is_dma, perr_is_cpu;

// 从机侧 ×10：每个设备一套完整端口（不再有公共通路 s_addr/s_wdata/...）
output            dev0_valid, ... ;   // 每设备：valid/we/addr/wdata/byte_en
input             dev0_ready, dev0_done;
input [31:0]      dev0_rdata;
```

**实现要点**：

1. 为每个主机做一份独立的地址译码（`h0_sel[9:0]`、`h1_sel[9:0]`）。
2. 每个设备端口：
   ```
   // 谁拥有这个设备，端口就接谁
   dev_i_* = own_of_device_i ? h1_* : h0_*
   dev_i_valid = own_of_device_i ? (h1_req_valid && h1_sel[i])
                                 : (h0_req_valid && h0_sel[i]);
   ```
   `own_of_device_i` 对恒 CPU 的设备（0/5/8/9）硬连线 0，其余取 `own[i]`。
   **这里不区分内存和外设**——10 个端口走同一段代码。
3. **回读必须按主机各自的选择来 mux**，不能再用现在那个全局 `__sel`（`:108-118`）：
   ```
   h0_req_rdata = mux_by(h0_sel 中唯一为 1 的那个设备的 rdata);
   h1_req_rdata = mux_by(h1_sel 中唯一为 1 的那个设备的 rdata);
   ```
   这是和现在最大的结构差异。两个主机可能同拍选中**不同**设备，各自拿各自的数据。
4. **违规响应**（严禁拉停，见 §7.3）：
   ```
   h0_violation = h0_req_valid && (h0 选中的设备 own==1)
   h1_violation = h1_req_valid && (h1 选中的设备 own==0，或该设备不可归 DMA)
   ```
   违例时对该主机返回 `ready=1, done=1, rdata=0`（与未译码地址的行为一致），
   并置 `perr_set`。**被违规拒绝的主机，其设备端口不发 valid。**

**落地时的三点差异**（`02b15ba`→`1c6dd61`，代码为准）：

1. **译码与应答各收成一个 `task`，两个主机各调一次**。上面"为每个主机做一份
   独立的译码"如果照字面抄成两段 always，就是同一张地址表写两遍 —— 改内存图
   时漏改一份会让 h1 静默译错。
2. ⚠ **`always @(*)` + `task` 有个坑，踩过**：iverilog 的隐式敏感表会追 task 的
   **参数**，但**追不进 task 内部读的模块级信号**。第一版把
   `dev_ready/dev_done/dev_rdata` 留给 task 自由读，结果"设备侧 `done` 已经拉高、
   主机侧 `done` 恒 0"，输出停在旧值。修法是把 task 要读的信号**全部做成参数**，
   让 `@(*)` 自动完整 —— 手维护显式敏感表迟早会漏，而漏了就是这种静默停住。
   注意 `make check` 与 yosys `check` **都发现不了**，只有功能仿真能抓。
3. 端口名是 `d0_*` .. `d9_*`（对应 §5.1 的设备号 0-9）；`dev_valid/dev_we/
   dev_ready/dev_done` 是 10 位扁平向量，`dev_addr/dev_wdata/dev_byte_en` 是
   **unpacked 数组** `[0:N_DEV-1]`，端口绑定用**一条拼接赋值**而不是 10 条逐设备
   切片。设备数提取成 `localparam N_DEV = 10`（**不是 parameter**：端口列表是逐个
   写死的，个数是结构性的、不可配置）。

### 5.5 接线（`rtl-design/soc_v2.v`）

```
cpu (主机口 0) ──┐
                 ├─ dbg_stop mux（现有，:86-90）──► h0 ──┐
dm  (主机口 0) ──┘                                      ├─ 北桥 ── 11 个设备端口
dma_ctrl (主机口 1) ────────────────────────────────────┘
```

- **RAM 例化名：`mem` = block0，`d1`..`d4` = data1-4**。本节初稿建议改成
  `mem0`/`mem1..mem4`（"这样 tb 编译失败得干脆，能立刻发现漏改的地方"），
  **落地时没采用**：那会再破坏 10 个 tb 的 `soc.mem.ram.mem[]`，而收益只是让
  改错时失败得更响。折中是保留 `mem` 指 block0，并在每个 tb 里加 `memw()`
  按块分派 —— 访问 0x4000 以上会读到 x（越界），不会静默给错数据。
- `intr_ctrl` 的地址由北桥译码后从**每设备自己的地址线**给出，掩码是
  `{22'h0, ic_addr[9:0]}`（不再是公共 `s_addr`）。新基址 `0xFFFF_F000` 下窗口
  `0xFFFF_F000-0xFFFF_F3FF` 仍然对得上。
- 中断线（**已落地**）：8 位本来是 `{dma_irq, uc1_tx_ready, uc1_rx_req, exti}`
  （`exti` 是 5 位），刚好占满，所以 `irq[7]` 是唯一的空位、正好给 DMA。
  **DMA 的中断号是 7**，ISR 入口表项在 `intr_ctrl` 偏移
  `0x20 + 4*7 = 0x3C` → 绝对地址 **`0xFFFF_F03C`**。
  加定时器之后（**已落地**）：

  ```verilog
  assign nb_irq_lines = {dma_irq, uc1_tx_ready,
                         uc1_rx_req, exti[4:2],
                         exti[1] | timer_irq1,   // 定时器通道 1 并到 irq1
                         exti[0] | timer_irq0};  // 定时器通道 0 并到 irq0
  ```

  即定时器的两个通道**借用了 exti[0]/exti[1] 这两条线**（线与，不是独占）。
  代价：中断号 0/1 不再能区分来源，ISR 要读 `intr_ctrl` 的挂起位或定时器的
  STATUS；好处是不占新中断号、exti 那条老路原样保留（定时器不使能时 irq 恒 0）。
- UART **发送完成**（`tx_empty` 的上升沿）也走了同一条"借 exti"的路
  （**已落地**）：`exti[2..4]` 在 `pico_dbg_top`/`pico_top` 里都硬接 `5'b0`，
  所以把事件**线与**到 `exti[4]`，**irq4**（ISR 表项 `0xFFFF_F030`）：

  ```verilog
  assign nb_irq_lines = {dma_irq, uc1_tx_ready,
                         uc1_rx_req, exti[4] | uc1_tx_done_evt,
                         exti[3:2],
                         exti[1] | timer_irq1,
                         exti[0] | timer_irq0};
  ```

  `uc1_tx_done_evt = uc1_tx_empty & ~uc1_tx_empty_q`（1 拍脉冲，q 复位 1）：
  送脉冲而不是电平，是因为 `tx_empty` 空闲时恒 1，电平中断会一清就重触发。
  细节与两条使用约束（关中断时事件会丢、与 exti[4] 线与）见 `agent/USART.md` §6。
- **流控请求的 mux（Q7）—— ⬜ 还没做**（属 P3）。做法是把 `soc_v2.v` 里的
  `uc1_rx_req` / `uc1_tx_ready`（`uart_dev` 已经在输出，目前只接到中断线上）
  按 `DREQ` 寄存器选一个送给 `dma_ctrl.dreq`。⚠ 但 `dma_ctrl.v` 目前**根本没有
  `dreq` / `dreq_sel` 端口**，所以下面这段是**设计、不是现状**：

  ```verilog
  // DREQ: 0 = usart1.rx_req（收到字节）, 1 = usart1.tx_ready（可以发）
  wire dma_dreq = (dreq_sel == 4'd0) ? uc1_rx_req   :
                  (dreq_sel == 4'd1) ? uc1_tx_ready : 1'b1;  // 其余 = 恒就绪
  ```

  这就是"外设直通"真正的使能条件：**usart RX → usart TX 用 `rx_req` 当节拍，
  内存 → usart TX 用 `tx_ready` 当节拍**。信号早就有了，只差接过来。

---

## 6. CPU / 微码要改什么

**结论：一行都不用改。**

DMA 寄存器就是普通内存映射寄存器，`lw` / `sw` 直接访问。启动就是一次 `sw`。
这是刻意的设计目标：**DMA 不新增指令、不新增寻址模式、不动微码。**

唯一要新增的"软件约定"是中断：DMA 完成中断走 `intr_ctrl` 的 irq7，所以：

- 初始化时写 `isr_addr[7]`（`0xFFFF_F03C`）指向 ISR 入口；
- 写 `isr_en`（`0xFFFF_F004`）的 bit7 使能；
- 写 `isr_trig_type`（`0xFFFF_F008`）的 bit7 选**电平触发**（DMA 的 irq 是电平）；
- ISR 里必须清 `STAT.done`（W1C）**和** `intr_ctrl` 的 `irqs`（`0xFFFF_F00C` W1C，
  `intr_ctrl.v:111` 是 `irqs <= ~req_wdata & irqs`）。

> ⚠ 这两个清除是**两个不同的寄存器**，漏一个会让中断反复触发。

**外设收发 / 直通的软件时序**（以 usart1 为例，Q7 做完之后）。

`usart1` 现在是 32 位寄存器（`devices/std-uart/uart_dev.v`，见 §7.9.1）：

| 偏移 | 名字 | 说明 |
|---|---|---|
| `+0x00` | `DATA` | 写 = 入 TX FIFO 一个字节（要 `tx_ready`，FIFO 满时丢弃）；读 = 从 RX FIFO 取一个 |
| `+0x04` | `DIV`  | 位周期 = `DIV+1` 个 clk（复位 116 = 13.5MHz 下 115200）|
| `+0x08` | `STAT` | bit0 `tx_ready`(TX FIFO 未满) / bit1 `rx_req` / bit2 `tx_busy` / bit3 `rx_full` / bit4 `rx_empty` |

所以数据寄存器是 `0xFFFF_F400`（`-0x0C00`）—— **读和写是同一个地址**，靠读写方向
区分收/发，这一点和旧 usart 一样。DMA 的 SRC/DST 正好也只认地址，所以下面这些
例子不用改。

```asm
; --- 收 8 个字节到 data1 ---
li   r1, (1<<1)|(1<<6)   ; data1 归 DMA + usart1 归 DMA（bit 号见 §5.1）
sw   r1, -0x3E0(r0)      ; OWN = 0xFFFF_FC20

li   r1, -0x0C00
sw   r1, -0x400(r0)      ; SRC  = usart1 数据寄存器（-0x400 是 DMA+0x00）
li   r1, 0x4000
sw   r1, -0x3FC(r0)      ; DST  = data1                      (+0x04)
li   r1, 8
sw   r1, -0x3F8(r0)      ; LEN  = 8                          (+0x08)
sw   r0, -0x3EC(r0)      ; SRC_INC = 0（外设寄存器地址固定）  (+0x14)
li   r1, 1
sw   r1, -0x3E8(r0)      ; DST_INC = +1（字节流写进内存）      (+0x18)
li   r1, 0
sw   r1, -0x3E4(r0)      ; DREQ = 0（usart1.rx_req）          (+0x1C)
li   r1, (1<<5)|(1<<1)|(1<<0)   ; pace | irq_en | en
sw   r1, -0x3F4(r0)      ; 启动                               (+0x0C)
; --- 之后 CPU 干别的；每来一个字节，dreq 才让它搬一笔 ---
```

**外设直通（usart 回显）只是把 DST 换成发送数据寄存器**（现在是一个 TX FIFO
的入口），其余一模一样：

```asm
li   r1, -0x0C00
sw   r1, -0x400(r0)      ; SRC = usart1 数据寄存器（读 = 取走收到的字节）
sw   r1, -0x3FC(r0)      ; DST = usart1 数据寄存器（写 = 发出去）
li   r1, 0
sw   r1, -0x3E8(r0)      ; DST_INC = 0（目标地址固定）
; pace 用 rx_req：收到一个字节就原样发回去 —— 一个不占 CPU 的硬件回显
```

> ⚠ 上面两段的目的地址都是"usart 数据寄存器"只是示意；**真实硬件里 RX 和 TX
> 可能是两个不同的偏移**（现在 `usart-controller.v` 把两者合在一个数据寄存器上，
> 靠读/写区分方向）。要分开发送/接收寄存器时，SRC/DST 用各自的偏移就行。

**注意：DMA 只认地址，不认"设备语义"。** 所以：

- 把 DMA 指向一个**有读副作用**的寄存器（RX FIFO）是**有意为之**，不是 bug；
- 但 SRC/DST 指错方向（比如 SRC 指 TX 寄存器）就会做出一堆莫名其妙的事。
  所有权白名单只管"能不能碰这个设备"，**管不了方向**，ISA 层面没有任何保护 ——
  这是软件的责任，值得在头文件里给每个外设寄存器写明"读=什么、写=什么"。

---

## 7. 容易踩的坑（本文最值钱的一节）

### 7.1 总线握手三条铁律

先读 `agent/握手总线协议.md`。这里只列在本项目里**踩过或差点踩到**的：

1. `req_ready` **只在 IDLE 拉高**（`ram_win_adapter.v:108`、`intr_ctrl.v:54`）。
   所以"等 ready"是一个**真实存在的等待**，不能假设它恒 1。
2. `req_done` 是**电平**，进 DONE 后一直保持到主机撤 `req_valid`
   （`ram_win_adapter.v:134`）。所以主机**必须**"收到 done 后撤 valid"，否则从机
   永远回不到 IDLE，下一笔事务永远发不出去。
3. 一次完整事务是：**等 ready → 抬 valid → 等 done（此时收 rdata）→ 撤 valid →
   等 ready**。少一步都会挂。

### 7.2 `own` 中途变更会撕裂事务 ⚠

端口 mux 是组合的。如果 CPU 在 DMA 有事务在飞时写 `OWN`，被切走的那个主机拿到的
`ready/done/rdata` 会突然变成另一个设备的，事务当场撕裂。

**推荐修法（便宜、彻底）**：每个设备端口**在事务开始时锁存一次 owner**，事务期间
用锁存值。

```verilog
// 每设备 2 个 FF，10 个设备 = 20 个 FF
always @(posedge clk)
  if (!dev_busy[i]) own_lat[i] <= own_i;     // 空闲时才跟随
// 端口 mux 用 own_lat[i]，不用 own_i
// dev_busy[i] = dev_valid[i]（valid 拉高到 done 撤下这段时间）
```

另一种选择是"写 OWN 时若 DMA 忙就丢弃这次写"，但**静默丢弃是最坏的行为**，不要用。

### 7.3 违规绝对不能拉停

如果 CPU 选中了一个 DMA 拥有的设备而硬件只是"不给响应"，CPU 的
`mc_wait_req_ready` 会**永远等下去** —— 而且这个设计**没有总线异常/陷阱通道**
（`intr_ctrl` 是唯一能打断 CPU 的机制），所以表现就是"板子突然不跑了，没有任何线索"。

**必须**返回一个错误事务：`ready=1, done=1, rdata=0`，并置粘滞的 `PERR`。
这和 `north_bridge_v2.v:117` 对未译码地址的处理一致，是现成的先例。

DMA 侧的违规另当别论：**必须中止传输并置 `STAT.err` + 拉中断**。静默继续搬 = 灾难。

### 7.4 `done` / `err` 必须 sticky + W1C + `in_txn` 保护

`gpio_reg.v:26-28` 那条注释已经把坑写清楚了：`odr` 是幂等的，所以主机多持一拍
`valid` 无所谓；**换成"写 1 清标志"这类寄存器就必须加一拍 `in_txn` 保护**，
否则主机多持一拍 valid 会触发两次。

DMA 的 `STAT.done` 正是 W1C 寄存器，所以 `dma_ctrl.v` 里必须加：

```verilog
reg in_txn;   // 从"本从机被选中且 valid"到"valid 撤下"之间为 1
// 只在 !in_txn 时才执行 W1C 动作
```

### 7.5 复位值 = 全 CPU

`OWN` 复位全 0。`STAT.done` 复位 0。**不要**让 DMA 上电就拥有任何设备。

### 7.6 `dbg_stop` 和 DMA 的关系（Q6，容易漏）

- DM 借用主机口 0，所以它**受同一套所有权约束**：DM 想写 RAM1 而 RAM1 归 DMA
  → 会拿到违规响应。`dbg.v` 已有的 `ST_BAD_ADDR` 路径正好可以复用它来报错。
- **CPU halt 时 DMA 还在跑**（DMA 在自由时钟上，和 DM/北桥/RAM 一样）。
  所以 DM 下载镜像时如果 DMA 正在搬，会出现"DM 写到一半、DMA 也在读"的撕裂。
- **建议**：`debug_stop` 有效时同时冻结 DMA（在 `dma_ctrl` 加一根 `freeze` 输入，
  或让 DM 先写 `CTL.en=0`）。v1 可以只写进文档 + 在 DM 里加一根 freeze。

### 7.7 `dbg.v` 的 `RAM_LIMIT`（✅ 已落地，⚠ **后来又被废除**）

> **⚠ 已被取代（2026-10）**：`RAM_LIMIT` 这个参数**已经删掉**了。
> 它用"连续前缀"近似"已分配"，在碎内存图下是钝尺子，而且等于把北桥的译码表
> 抄第二份。现在改由北桥给 `h0_nodev` / `h0_viol` 两根组合信号，DM 当场取用，
> 于是**内存和 MMIO 完全平等**（LB/SB 到 `0xFFFF_F800` 现在是允许的）。
> 详见 `doc/debug-system-design.md` 的"内存与 MMIO 平等"一节。
> 下面的内容保留为历史记录。
>
> **2026-10-17 补充**：RTL 里确实没有这个参数了，但**主机侧** `tops/dbg/dbg_host.py`
> 还留着同名常量（只用于"镜像必须落在 RAM 内"和 SB 越界自检）。data1-4 加深到
> 8K 之后 RAM 变成 `0x0000-0xBFFF`，那个常量同步改成了 `0xC000`。

`tops/dbg/dbg.v` 原来是 `RAM_LIMIT = 32'h0001_0000`，语义是"RAM = 低 64K 的单一上界"。
新图下 RAM 是**连续的低 32K**（`0x0000_0000-0x0000_7FFF`），所以单一上界正好还能用，
已经改成：

```verilog
parameter [31:0] RAM_LIMIT = 32'h0000_8000,   // 低 32K 全是 RAM
```

`tops/dbg/dbg_host.py` 里的同名常量也一起改了（它是主机侧的镜像，两边必须一致）。
**这条是内存图重构的直接后果、不是可选项**：不改的话 DM 会往 `0x8000-0xFFFF` 那个
空洞里写，而北桥对未译码地址是**静默成功**（`done=ready=1`），表现就是"下载成功
但不跑"。

比"DMA 版旧方案"的两段不连续区间简单得多。**但更稳的做法是复用北桥的译码结果**
（"这笔事务是不是内存设备"），而不是自己再算一遍 —— 那条注释（`dbg.v:61`）已经
抱怨过"不自己查一遍就会静默失败"。

连带：`tbs/dbg-tb.v:260` 断言 `0x0001_0000` 是坏地址（`ST_BAD_ADDR`）。新图下
`0x0001_0000` 落在**中间空洞**里 → 未译码 → 仍然判坏地址，**用例碰巧还能用**，
但它命中的理由从"超出 RAM 上界"变成了"未分配地址"，注释要跟着改。
另外这时要补一个新用例：`0x0000_8000`（空洞的下边界）和 `0xFFFF_8000`（MMIO 下边界）。

> 顺带一个要你定的问题（Q8）：DM 的白名单只允许 RAM（现在是 0x0000-0xBFFF），还是也放开到 MMIO？
> 调试时能直接 dump DMA 寄存器 / 读 GPIO 状态很有用，但等于给下载器一个"能改
> 外设"的后门。我倾向放开 MMIO 但**排除 OWN**（否则主机脚本能隔着调试器改所有权）。

### 7.8 单口 RAM 的边界（重复一次，因为它决定判据 B）

DMA 能碰的是 data1-4 和（可归它的）外设。**block0 里的东西（代码、栈、全局量）
DMA 一律碰不到**，所以所有 DMA 缓冲区必须在 data1-4 里。反过来，这也意味着 CPU
的取指和数据访问永远落在 block0，和 DMA 用不同的物理 RAM —— 判据 B 才能成立。

### 7.9 流控：没有请求线，"外设直通"只是名义上可行 ⚠（Q7）

DMA 作为通用总线主机，**"能不能搬外设"是所有权问题，"搬得对不对"是节拍问题**。
两者必须分开看：

- 内存 → GPIO（本次主场景）：GPIO 是"随时可写"的，全速搬就是对的 ✓
- 内存 → usart TX：**TX 侧现在有 2047 字节 FIFO**（`uart_dev`），DMA 可以
  6 拍/字节成批灌；但 FIFO **满**时写入仍会被丢弃 ✗ —— 所以"内存 → TX"仍要用
  `tx_ready`（= `~tx_fifo_full`）律速，只是它从"发完一个字节才放行（87 µs）"
  变成了"FIFO 有空位就放行"，节奏宽松得多。
- usart RX → 内存：新 `uart_dev` 的读是**安全的**：FIFO 空时读回 0 且**不弹出**
  （不会把空当数据搬走），有数据才 pop 一个。但"什么时候该读"仍然要问
  `rx_req`，否则 DMA 只会在同一时刻反复搬同一格 ✗
- usart RX → usart TX（直通）：读侧踩 `rx_req`，写侧踩 `tx_ready`（FIFO 满才停）✗

**修法：每笔传输前等一次外设的"我准备好了"信号**（`S_PACE` / `CTL.pace` / `DREQ`
寄存器，见 §4.1 / §5.3 / §5.5）。**好消息是信号早就有了**：串口设备一直在输出
`rx_req` 和 `tx_ready`（现在来自 `devices/std-uart/uart_dev.v`，见 §7.9.1），
`soc_v2.v` 里目前只把它们接到中断线上。接一根到 DMA 即可。

语义约定：

| `DREQ` | 源 | 含义 | 配在哪一侧 |
|---|---|---|---|
| 0 | `usart1.rx_req` | 收到一个字节 | 收包 / RX→TX 直通 |
| 1 | `usart1.tx_ready` | TX FIFO 有空间（`~tx_fifo_full`）可以收 | 发包 / 内存→TX |
| 其他 | 恒 1 | 全速（等价于 `pace=0`） | 内存↔内存、GPIO 波形 |

**一个容易忽略的坑：等的是"电平"还是"脉冲"。**
`uart_dev` 输出的 `rx_req` / `tx_ready` **两个都是电平**，而且是"当前状态"而不是
"事件"：
- `rx_req    = ~rx_fifo_empty` —— FIFO 里有字节就一直为 1，读完才落下；
- `tx_ready  = ~tx_fifo_full`  —— TX FIFO 有空位就一直为 1，几乎恒为 1；
  要等"真的发完"得看 `tx_busy`（当前帧）或另加 `tx_empty` 位，不能拿 `tx_ready` 当
  "发送完成"用。

电平的好处是 DMA 那个 6 拍一拍的状态机不会漏（脉冲会被漏掉，那就得在外设侧加
sticky 位）。**代价是节奏由消费速度决定**：`rx_req` 为高时 DMA 会连搬到 LEN 用完
或 FIFO 读空为止 —— 这正是收包想要的行为。

> **v1 可以不做流控**（`dreq` 接常量 1），代价是外设直通只能算"架构上支持"，
> 不能算"能用"。建议把它排在 P3（和中断一起，反正都要动 `soc_v2.v` 的连线）。

### 7.9.1 串口设备换成了 `uart_dev`（P3 前置）

原来的 `legacy/usart/usart-controller.v` 已经不在 SoC 里了，替换成
`devices/std-uart/uart_dev.v`：

| | 旧 `usart_ctrl` | 新 `uart_dev` |
|---|---|---|
| 串口本体 | `legacy/usart/usart-{tx,rx}.v` | `devices/std-uart/uart_{tx,rx}_std_impl.v`，**与调试模块 DM 共用同一份** |
| RX FIFO | `fifo_32B.v`（32 字节） | `devices/fifo/`（2048 字节存储、**2047 可用**，一块 18Kb BSRAM）|
| TX FIFO | 无（只有一级发送寄存器） | `devices/fifo/`（同上，**第二块** 18Kb BSRAM）|
| 波特率 | `parameter`，换时钟要重出比特流 | **`DIV` 寄存器**（+0x04），运行时可写 |
| 寄存器 | 8 位，`+0=data / +1=cfg(clk_sw)` | 32 位，`+0x00/+0x04/+0x08` |
| `rx_req` / `tx_ready` | 有 | **保留**（本节的流控就指着它们）|

对 DMA 的意义：**流控要的两根线一根没少，而且语义更清楚了**（都是电平，见上）。
现在 RX/TX 两侧各有 2047 字节 FIFO：**内存 → TX** 可以成批灌，`tx_ready` 的
含义变成"FIFO 有空位"；但 FIFO 满时写入仍会丢，所以 `tx_ready` 律速仍然必需。

⚠ 寄存器布局变了，所以任何直接读写 `0xFFFF_F400` 的旧程序都要改。已经从 C 侧
改过的：`legacy/usart/*.c`、`devices/virt-usart-term/*.c`。

### 7.9.2 实测：DMA 直接灌 UART TX 能不能用（2026-11-08，Tang Nano 20K）

用 `tops/dbg/prog/dma_uart_tx.s` + `python3 tops/dbg/dma_uart_check.py` 在板上
（27 MHz、`DIV=233` = 115200、一帧 2340 拍，程序自己用定时器量）跑了三种情形。
一个传输 = 写一次 `DATA` = 发 1 个字节（`SRC_INC=0` 固定源，`DST_INC=0` 固定打 DATA）。

| 情形 | LEN | 折算上线字节 | 结果 |
|---|---|---|---|
| A 整块（< FIFO） | 1024 | **1024** | 全部送达：`CNT=1023`、`done=1 err=0`、`PERR=0`，总耗时 88.8 ms（= 1024 帧） |
| B 整块（> FIFO） | 4000 | **2067**（期望 4000） | **静默丢了约 1933 字节**：DMA 照搬完 4000 次（`CNT=3999`、`done=1 err=0`、没有 PERR），但 FIFO 满后的写入被 `uart_dev` 悄悄丢弃，总耗时 179 ms（≈ 2047 帧 + DMA 期间已发的十几帧） |
| C 分块（软件流控） | 2×2000 | **4002** | 全部送达：每块 ≤ FIFO 深度，块间等 `tx_empty` 再发下一块，总耗时 346.8 ms（= 4000 帧） |

结论：

1. **"直接连"在总线层面成立**：`OWN[6]=1` 把 usart1 交给 DMA 之后，DMA 直接写
   `0xFFFF_F400` 就能发字节，`PERR` 全程为 0、DMA 也不报错。
2. **但没有节拍（DREQ）就不安全**：DMA 全速搬（~6 拍/字），只比线速快两个数量级，
   FIFO 一满写入就丢；`uart_dev` 的"满时丢弃"**不回报给总线**，所以 DMA 侧的
   `done/err/CNT` 全部正常 —— 这类丢包**只能靠时间/字节数反推**才能发现。
3. **可用的软件姿势 = 分块**：每块 ≤ 2047 字节，块间等 `tx_empty`。注意块间要把
   `OWN[6]` 还给 CPU 才能读 `STAT`（DMA 拥有 usart1 时 CPU 读 `0xFFFF_F400`
   会被北桥判违规、记 `PERR`）；分块越碎，CPU 参与越多，"DMA 直通"的收益越弱。
4. **想要真正"直通"就得补硬件**，二选一：
   * 按 §7.9 的规划实现 `DREQ`/`pace`（每笔传输前等 `tx_ready`），DMA 就能跑到
     FIFO 有空位为止 —— 这是正道；
   * 或者用已经能用的 **irq4（发送完成）** 在 ISR 里续下一块 DMA（`DMA` 寄存器
     恒归 CPU，ISR 里可写；不需要把 uart 的所有权还回去），代价是块边界有
     几十拍的 ISR 延迟。

> 复现：`python3 tops/dbg/dma_uart_check.py`（板子里要有含 `uart_dev`/`DMA` 的
> 比特流；**不需要**把用户 UART pin 73/74 接出来 —— 字节走到芯片内部发送器
> 就算数，结果全从调试口读 RAM）。脚本对 A/C 判"全部送达"、对 B 判"确实丢"，
> 这样将来谁动了 `uart_dev` 的满策略或给 DMA 加了 DREQ，这里会立刻变红/变绿。

### 7.10 外设寄存器有写副作用 —— "一笔传输恰好一次写"是契约 ⚠

外设寄存器和内存**不等价**：写一次可能就清一个标志、推一个 FIFO、翻转一个引脚。
所以 DMA 必须保证**一笔传输 = 恰好一次读 + 恰好一次写**，不能因为重试或多持一拍
valid 就写两次。

`gpio_reg.v:26-28` 那条注释已经把这个坑写清楚了（"本寄存器是幂等的，所以没加
`in_txn` 保护；换成写 1 清中断那类寄存器时必须加"）。DMA 侧的对策：

1. **`m_req_valid && m_req_we` 只在一拍为真**——本 FSM 里就是 `S_WR_WAIT` 那一拍，
   所以天然满足。**这条性质要当契约守住**，不要在优化（比如 §5.3 提到的流水化）
   时把 valid 拉长。
2. **不要重试**。`perr` 就中止，不要"重发一次看看"——重发等于写两次。
3. 目标外设如果是 W1C / 写触发型，**先确认它的从机口是"done = valid"**（一拍完成）
   还是"done 延迟"。`gpio_reg.v:36` 是 `req_done = 1'b1`（恒 1），这种从机拿到 valid
   就会一直写；如果它又有副作用，valid 被多持一拍就重复触发。

---

## 8. 分阶段实施计划

每个阶段都**独立可回归**。不要跳阶段，尤其是 P0 必须在 P1 之前绿掉。

> 状态图例：✅ 已落地（附提交号） / 🔶 部分 / ⬜ 未做。

### P0：内存图搬迁（无 DMA）—— ✅ 已落地 `bcb8292`

**改**：`wide_ram` 的例化参数（block0 `AW=12`、data1-4 `AW=10`）、新增 5 份例化、
`north_bridge_v2.v` 的译码、`rtl-design/soc_v2.v`、§3.5 列出的全部文件、
约 10 个 tb 的层次路径。

**验收**（实际跑的命令；套件数已从当时写的 7 涨到 10）：

```bash
for s in run.sh run_mem.sh run_br.sh run_jmp.sh run_muldiv.sh \
         run_intr_cpu.sh run_ramwin.sh run_dma.sh run_dma_vs_cpu.sh run_owner.sh; do
    bash test-instr/autotest/$s || echo "FAIL $s"
done
make jal-tb && make dbg-sim
```

结果：10 套全绿 + `jal-tb` + `dbg-sim`(39 项)；`dma_vs_cpu` 拍数
**54.00 / 6.00 / 9.00x 与重构前一致**（block0 仍是 2 拍对齐访问，取指路径没动）——
这正是"只改地址和路径、不改测试内容"那条验收标准。

**顺带修了一个汇编器的潜伏 bug**：`tools/assembler/src/lexer.c` 的 `parse_imm`
在 `str+2` 上判进制前缀，带符号就错位，所以**负十六进制字面量一直是坏的**
（`-1` / `-2048` 这类十进制负数是好的，所以一直没被发现）。而新内存图的程序全靠
`-0x800` 这种写法。配套在 `Makefile` 和 7 个 `run*.sh` 里加了"汇编器源码改了
就自动重编"——`bin/` 不进版本库，不重编就会拿旧二进制去汇编、报一个看不懂的错。

**仍未做**：`sw r1, -0x800(r0)` 的**真硬件**验收（要等 P5 上机）。综合一直没跑，
所以 §3.4 的"BSRAM 32→16 块"**还没有实测数字**。

### P1：北桥 2 主 N 从 + OWN / PERR —— ✅ 已落地 `02b15ba`→`1c6dd61`

**改**：`north_bridge_v2.v`（两主机口 + 端口 mux + 违规响应 + per-device owner
锁存）、新增 `rtl-design/bus_ctrl_reg.v`、`soc_v2.v` 接线。

**与原计划的一处差异**：原计划说"DMA 主机口临时接常量 0"，实际**直接把
`dma_ctrl` 接上了**（P2 的引擎本来就已经存在且测过），所以设备 8（面向 CPU 的
寄存器窗）和主机口 1（面向设备的搬运口）都是真接线，不是占位。

**验收**：`test-instr/autotest/owner_tb.v` + `run_owner.sh`，**35 项全绿**。
它**不跑 CPU**，直接以两个总线主机的身份驱动 h0/h1 —— 这是唯一能构造
"同拍两个主机访问不同设备"与"事务在飞时改 `OWN`"的办法，CPU 级测试做不到。
对照原计划的 6 条：

| 原计划 | 实际用例 |
|---|---|
| 1. 复位 `own=0`；h1 读 block0 违规 | TC1 + TC8（`fixed.block0.dma`） |
| 2. `OWN[1]=1` 后 h0 访问 data1 → `done=1/rdata=0` 不卡死 + PERR | TC3 / TC4（用 gpio 而非 data1，机制完全相同） |
| 3. h1 访问 block0 / intr / dma / bctl → 违规 | TC8（四个恒 CPU 设备一起验） |
| 4. 外设也能归 DMA（`OWN[6]`） | TC5（usart1 违规）+ TC6（gpio 合法写成功） |
| 5. `own` 事务中途变更不撕裂 | TC9（**并额外断言重叠真的发生了**，否则这条是空跑） |
| 6. `PERR` 的 W1C；只读位写不进 | TC7 + TC2（掩码）+ TC8 |

**额外补的**：违规时**设备端口不发 valid**（TC3/TC5 断言被拒的设备根本没被碰过）；
`PERR` 的 DMA / CPU / 内存 三个标记位。

**仍未做**：Q6（`debug_stop` 不冻结 DMA，§7.6）。

### P2：DMA 引擎本体（不接中断，不做流控）—— ✅ 已落地 `8e16c62`，且已接进 soc

**改**：新增 `rtl-design/dma_ctrl.v`，`soc_v2.v` 把主机口 1 接上，
`dreq` 临时接常量 1。

> ⚠ **与计划的两点差异**：
> 1. 计划把"组件级单独验"和"接进 soc"分成两步，实际**两步都完成了**：
>    `dma_ctrl` 既能在 `dma_tb.v` 里用小译码器单独测，也已经在 `soc_v2.v` 里
>    接上了北桥的设备 8（面向 CPU 的寄存器窗）与主机口 1（面向设备的搬运口）。
>    **但它还没被端到端跑过** —— 真正让它搬数据的那支程序属于 P3。
> 2. 计划写"`dreq` 临时接常量 1"，实际是**这个输入根本还不存在**：
>    `dma_ctrl.v` 没有 `dreq`/`dreq_sel` 端口，原型就是全速搬。
>    "接常量 1"和"没有这根线"在行为上等价，但别被文档误导去找那个常量。

**验收**：新增 `test-instr/autotest/dma_tb.v`（**已实现，54 项全绿**）：

1. `LEN=0` → 立刻 done，总线上一笔事务都没有；
2. `LEN=1`、宽度 4、`SRC_INC=0`、`DST_INC=0` → 读 1 写 1；
3. `LEN=114`、`SRC_INC=4`、`DST_INC=0` → 逐笔检查 DST 上出现的**数据序列**与内存一致；
4. `SRC_INC=DST_INC=4` 的 memcpy：RAM → RAM，结束后逐字比对；
5. 宽度 1 / 2 的搬运；**非对齐搬字**（不拦，必须正确）；
6. **步长专项**：`SRC_INC=-4` 倒序搬字 / `SRC_INC=3, DST_INC=1` 每 3 字节采样成字节流 /
   `DST_INC=2` 目标跳写 / `DST_INC=-4` 目标倒序；
7. `perr` 触发 → `busy` 落下、`STAT.err=1`、**不再产生新事务**；
8. 软件中止（写 `CTL=0`）→ 真的冻住；
9. `cyclic=1` → 跑满一轮自动回到第二轮（数事务数）；
10. 中断：`done && irq_en` → `irq` 拉高，清 `done` → 落下。

> 这 10 条已由现有的组件级 tb 覆盖（它自带一个 mini 译码器，把内存和虚拟 GPIO
> 挂在 DMA 主机口上）。**P2 的"接进 soc"是另一步**，验收方式是把同一份 tb 的
> 激励换成走真北桥 —— 或者更省事：P1 的 `owner_tb` + P2 的 `dma_tb` 都绿了之后，
> 直接在 P3 的端到端里验。

### P3：中断 + 流控 + 软件端到端

**改**：
- `soc_v2.v` 的 `nb_irq_lines` 接 `irq[7]`；
- `soc_v2.v` 把 `uc1_rx_req` / `uc1_tx_ready` 按 `DREQ` mux 到 `dma_ctrl.dreq`（§5.5）；
- `dma_ctrl` 实现 `S_PACE`（§5.3）；
- 新增 `tops/blinky/prog/dma_wave.s`（波形）和 `tops/blinky/prog/dma_echo.s`（直通）。

**验收**：新增 `test-instr/autotest/dma_intr_tb.v`（或扩 `intr_cpu_tb.v`）：

1. ISR 入口 `0xFFFF_F03C` 被正确跳转；
2. ISR 里同时清 `STAT.done` 和 `intr_ctrl` 的 `irqs`（漏一个 → 反复进 ISR，
   这一条必须显式测）；
3. **判据 A**：GPIO 写事件序列 == 预期波形；
4. **判据 B**：见 §9.2；
5. **流控**：`pace=1` + `DREQ=rx_req`，人为把 `rx_req` 拉低一段，确认 DMA
   **停在 `S_PACE` 不动**、且这期间 CPU 的计数循环不受影响；
6. **外设直通**：tb 往 usart RX 灌 N 个字节，确认 TX 出来的字节序完全一致
   （这就是外设到外设）。

### P4：收尾

- `tops/dbg/dbg.v` 的 `RAM_LIMIT` 改成低 32K（§7.7）；
- `tbs/dbg-tb.v:260` 的用例注释更新，并补空洞边界 / MMIO 边界的用例；
- `debug_stop` 冻结 DMA（§7.6）；
- Q8：DM 白名单要不要放开 MMIO；
- `doc/` 里的内存图文档同步（`doc/abi.md`、`doc/assembly_syntax.md:437`）；
- 更新本文的"状态"行。

### P5：上机性能基线（**DMA 在真板上跑通之后**）

这一阶段不做新功能，只做**测量**，产物是 §9.5 的那张表。

- **前置（建议提前到 P2/P3 顺手做）**：在 MMIO 预留槽加一个自由运行的 32 位周期
  计数器（§9.5 方案 B）。没有它，上机只能靠主机串口计时，精度和复现性都差；
- 把 `dma_vs_cpu.asm`（CPU 版循环，**已进 autotest**）和 `dma_wave.s`（DMA 版）
  用**同一个时钟、
  同一份 bitstream、同一组 `extra_flags`** 各跑一遍，记录拍数；
- 跑判据 B 的硬件版：同一支程序跑两组（不启动 DMA / 启动 DMA），比较 CPU 那段的
  耗时**必须相等**；
- 把结果填回 §9.5 的表，并和仿真基线（CPU 54 / DMA 6 / 9.00x）对比，差距大的话
  在本文记下原因（时序余量？桥的 mux 层数？时钟频率？）。

> 这一阶段的意义不在"再验一遍功能"，而在**验证 §2.2 那个"不需要仲裁器 ⇒ 真并行"
> 的结论在真硅上是否成立**。仿真是零延迟模型，它证明不了时序余量。

---

## 9. 验证计划

### 9.1 层次划分（沿用仓库现有习惯）

| 层次 | 文件 | 依赖 |
|---|---|---|
| 组件级 | `owner_tb.v`、`dma_tb.v` | 只编译北桥 + `bus_ctrl_reg`（+ `dma_ctrl`），**不跑 CPU、不要汇编器** —— 快、好定位 |
| CPU 级 | `intr_cpu_tb.v` 的写法 | 跑真程序，验中断通路 |
| 端到端 | `dma_intr_tb.v` | 判据 A/B |

组件级 tb **不要读 `./data/mcode_init.hex`**（那是微码，只有 CPU 级才需要），
这样它们能像 `intr_ctrl_tb` 一样秒级跑完。

### 9.2 判据 B 的测法（并发是不是真的）

同一支程序，两组：

```
A 组：不启动 DMA，跑计数循环到结束，记下计数器值 N_A
B 组：启动 DMA 后跑同一个循环，记下计数器值 N_D
判据：N_A == N_D
```

两边必须**逐拍相同**才叫真并行。如果 `N_D < N_A`，说明 CPU 被 DMA 拖慢了 ——
这时要回头查：CPU 的访问是不是落到了 DMA 拥有的设备上（占用了同一块 RAM）。

> 这个测试同时是回归、又是架构的说明书。挂在 `dma_intr_tb.v` 里，失败信息里
> 直接打印 `N_A` / `N_D` 和差值。

### 9.3 判据 C 的测法（失败不卡死）

故意让 CPU 在 DMA 忙时去读 data1：

- 必须拿到 `done=1`（不能超时）；
- 读回值 0；
- `PERR` 记录正确；
- **CPU 继续往下跑**（程序里紧接着写一个"我还活着"的标志字，tb 检查它）。

这条测试的价值在于：它把"死等"这种最难查的故障变成了一个二值断言。

### 9.4 外设侧的三条专项（P3，`dma_intr_tb.v` / 扩 `intr_cpu_tb.v`）

外设不是内存，测法也不一样。三条必须有：

1. **写副作用只发生一次**（§7.10）。用一个 tb 侧的"计数型从机"（每收到一笔写事务
   就把计数器 +1），挂成 DMA 的目标，确认 `LEN=N` 时计数器恰好 `= N`。
   这条能抓住"valid 被多持一拍"和"违规后重试"这两类 bug；
2. **流控真的会停**（§7.9）。`pace=1`、`DREQ=rx_req`，人为把 `rx_req` 拉低 200 拍，
   确认：DMA `busy` 仍为 1 但**一笔事务都不发**（数 `mtot`），且这 200 拍里 CPU 的
   计数循环照常跑（判据 B 的外设版）；
3. **外设到外设的字节序**。tb 往 usart RX 依次灌一个可识别的序列（比如 0x10,0x11,…），
   把 SRC/DST 都指向 usart 数据寄存器、`pace=rx_req`，确认 TX 出去的序列**逐字节相同**。
   这条是"直通"的定义式验收。

> 第 1 条建议在 P2 就顺手加进 `dma_tb.v`（那里已经有 mini 译码器，加一个计数从机很便宜），
> 不要拖到 P3 —— 它是"一笔传输恰好一次写"这条契约的唯一机械保障。

### 9.5 上机后的性能对比：DMA vs CPU 搬数据到 GPIO（**待做**）

**仿真里已经量过一遍**（真微码 + 真 RTL，程序见 §12 的 `dma_vs_cpu.asm`，
跑法 `bash test-instr/autotest/run_dma_vs_cpu.sh`）：

| | 拍/样本 | 怎么量的 |
|---|---|---|
| **CPU 版**拷贝循环 | **46.00** | `lw` + `sw` + 2×`addi` + `bneq`，100 个样本，数首末两笔 GPIO 写之间的拍数 |
| **DMA 版** | **6.00** | 组件级实测（`dma_tb` 的 114 次波形输出：684 拍 / 114） |
| **倍数** | **7.67x** | |

> **2026-11 取指预取之后重测**（`rtl-design/instr_prefetch.v`）：CPU 侧从
> 54.00 降到 **46.00** 拍/样本，倍数 9.00x → 7.67x。预取之前 CPU 那 54 拍里
> 40 拍（74%）是取指（单条指令的取指公操作 8 拍，IPC 表里单微步指令恰好
> 9.00 CPI）；预取之后取指不再占指令时间，单微步指令降到 **6.00 CPI** ——
> 这是**总线事务本身的成本**（4 拍事务 + 1 拍握手 turnaround + …，取指事务
> 与数据事务共用一根主机口），不是微码开销。所以这个循环的剩余成本主要是
> 5 条指令 × 6 拍取指 + 两次数据访存，DMA 的优势仍然来自"不用取指令"。

CPU 那 46 拍里真正的数据搬运只占约 10 拍（`lw` 6 + `sw` 4），大部分仍然是
"为了搬这一个字，把循环里 5 条指令的取指事务又跑了一遍"。

**DMA 上机跑通之后，必须在真板上再量一次**，三个理由：

1. **时序余量**：仿真是零延迟的拍数模型。上板后 27MHz 下的实际拍数会受 BSRAM 读
   延迟、桥的 mux 层数、GPIO 扇出影响 —— **拍数可能变多，倍数可能变小**。
2. **判据 B 的硬件版**（§9.2）：仿真只能证明"两边用不同的 RAM 所以互不拖慢"。
   真板上要验的是**CPU 跑别的事情 + DMA 同时搬 114 个样本时，CPU 那段耗时与不
   启动 DMA 时完全相同**。这才是"上机"两个字真正的含义。
3. **给 icache 留基线**：取指仍然是主要成本（单条指令一笔取指事务 ≈6 拍），
   所以以后给取指开专用通路（block0 双口 / icache）时，这个 7.67x 还会继续掉。
   现在量一个基线，将来才有对照物。

**测量方法 —— 现在没有周期计数器，这是要先解决的一件事**：

| 方案 | 做法 | 代价 |
|---|---|---|
| A. 主机侧计时 | 程序在开始/结束各往 USART 发一个标记字节，主机串口打时间戳；样本数取大（≥10000）时串口开销可忽略 | 零硬件成本；精度受 USB/驱动抖动影响（好在比的是两次墙上时间之**比**，抖动部分抵消） |
| B. **加一个自由运行的周期计数器** | 在 MMIO 预留槽里开一个只读的 32 位自由计数器（`agent/hsb_timer.v` 的思路），程序读两次相减 | 一个 32 位加法器 + 32 个 FF，**对以后所有性能测试都有用** |
| C. 借调试器 | `dbg.v` 停机后读内存/寄存器 —— 但 CPU 自己没计时器，读不到拍数 | 不可行，除非先做 B |

**建议做 B**：一个自由运行的 32 位计数器放在 MMIO 的空槽（比如 `0xFFFF_E000`，
偏移 `-0x2000`），是这批工作里性价比最高的一件事 —— 它把"上机测性能"从"靠主机
串口凑合"变成一条能写进汇编的精确测量：

```asm
lw   r1, -0x2000(r0)     ; 读计数器 t0
... 被测代码 ...
lw   r2, -0x2000(r0)     ; 读计数器 t1
sub  r3, r2, r1          ; 耗时（拍）
```

**要记录的产物**（写回本节即可，不必另开文档）：

```
日期 / 板卡 / 时钟 / extra_flags:

CPU 版    ：______ 拍/样本   （或 ______ ms / 10000 样本）
DMA 版    ：______ 拍/样本   （或 ______ ms / 10000 样本）
倍数      ：______ x         （仿真基线 9.00x）

判据 B（硬件）：CPU 单独跑 ______ ms，CPU+DMA 并发跑 ______ ms   （应当相等）
```

> ⚠ 对比必须在**同一块 bitstream、同一个时钟、同一支程序**下做；换过
> `extra_flags`（比如开没开 `USE_MULDIV`）就没有可比性。

---

## 10. 资源预算

| 项 | BSRAM（18Kb 块） | 说明 |
|---|---|---|
| 现在（AW=14 单块 64KB） | 32 | `/tmp/ramwrap.json` 实测 |
| P0 之后（block0 `AW=12` + data1-4 `AW=10`） | **16** | block0 8 块（4096×32）+ data 4×2 块 |
| DMA + bus_ctrl_reg | 0 | 纯寄存器 |
| **合计** | **16** | **净释放 16 块** |

LUT/FF：`dma_ctrl` 约 32 位加法器 ×2 + 比较器 ≈ 100 LUT / 100 FF；
`bus_ctrl_reg` < 100 LUT；北桥从"一套译码 + 一个回读 mux"变成"两套译码 + 两个回读
mux"，大约翻倍，仍是几百 LUT 量级。GW2AR-18 有 20736 LUT4 / 15552 FF，**完全够**。
（这些是估算，P2 完成后用 `make -C tops/blinky synth` 的报告核一遍。）

> **P2 原型实测**（`yosys -p "read_verilog rtl-design/dma_ctrl.v; synth_gowin
> -family gw2a -top dma_ctrl"`）：**0 BSRAM**、**368 FF**、LUT/MUX 约 **1079 个 LUT 位**
> + 96 ALU。比上面那句"≈100 LUT"高一个量级 —— 32 位寄存器本身就要 ~130 FF，
> 两个 32 位加法器和 `cnt+1 == LEN` 的比较器是 LUT 大户。占器件约 5%，
> 可以接受，但**上面那行估算偏乐观，以实测为准**。
>
> 步长从 1 位开关换成两个 32 位补码寄存器之后：FF 245 → 368（多了 `r_sinc` /
> `r_dinc` / `cur_sinc` / `cur_dinc` 共 128 个），LUT 几乎没变（1079 vs 1040）——
> 因为两个 32 位加法器取代了原来的条件自增逻辑，"自定义步长"基本是白送的。

---

## 11. 待定问题（动手前请先答）

| # | 问题 | 我的建议 | 卡住的阶段 |
|---|---|---|---|
| Q3 | 违规响应 | 返回 `done=1/rdata=0` + 粘滞 PERR + DMA 中止置 err（理由见 §7.3） | P1 |
| Q4 | GPIO 加宽？现在 `gpio_reg.v` 的 `odr` 只有 1 位，写 4 字节只有 bit0 有用 | 若目标是"多位并行波形"必须先加宽（连带 `tops/*/ .cst` 引脚）；若只是单比特翻转序列则不用 | P2 |
| Q5 | 一次性 vs cyclic | v1 先做一次性，`CTL[2]` 位预留；cyclic 是波形输出的真正理由，但可以 P2 之后再补 | P2 |
| **Q7** | **外设请求线 / 流控**：`dreq` 从哪来、等电平还是等脉冲 | 见 §7.9。**建议做**：`usart_ctrl` 的 `rx_req` / `tx_ready` 已经在了，只差一根线；不做的话"外设直通"只是名义上可行 | P3 |
| Q6 | `debug_stop` 要不要冻结 DMA | 要（§7.6），v1 至少写进文档 | P4 |
| Q8 | DM 的白名单要不要放开到 MMIO | 建议放开但**排除 OWN**（否则主机脚本能隔着调试器改所有权） | P4 |

**已解决的两个**：Q1（C 运行时栈）——栈就在 block0 里从 `0x4000` 向下，`emit.c:506`
从 `lui sp, 0x10` 改成 `lui sp, 0x4`，不再和 MMIO 打架。Q2（data 块怎么放）——
连续的 8K 步进（`0x4000/0x6000/0x8000/0xA000`），CPU/DMA 都能把 32K 当一个连续
缓冲区走指针（2026-10-17 由 4K 步进加深而来，见 §3.1）。

---

## 12. 文件清单

**新增**（✅ = 已落地，附提交号）

| 文件 | 说明 | 状态 |
|---|---|---|
| `rtl-design/bus_ctrl_reg.v` | OWN / PERR 寄存器（§5.2） | ✅ `02b15ba` |
| `rtl-design/dma_ctrl.v` | DMA 引擎（§5.3） | ✅ `8e16c62` |
| `test-instr/autotest/owner_tb.v` + `run_owner.sh` | 所有权 + 违规 + 中途变更的组件级 tb（P1），**35 项** | ✅ `02b15ba` |
| `test-instr/autotest/dma_tb.v` + `run_dma.sh` | DMA 引擎组件级 tb（P2），**54 项** | ✅ `8e16c62` |
| `test-instr/autotest/dma_vs_cpu.asm` + `dma_vs_cpu_tb.v` + `run_dma_vs_cpu.sh` | CPU 版 RAM→GPIO 拷贝循环 + 拍数统计（§9.5），**54.00 拍/样本 / 9.00x** | ✅ `d7aa216` |
| `test-instr/autotest/dma_intr_tb.v` + `run_dma_intr.sh` | 中断 + 流控 + 外设直通 + 判据 A/B/C（P3） | ⬜ |
| `tops/blinky/prog/dma_wave.s` | 端到端波形程序（P3） | ⬜ |
| `tops/blinky/prog/dma_echo.s` | 外设直通（usart 回显）程序（P3） | ⬜ |
| `rtl-design/perf_counter.v`（可选，§9.5 方案 B） | 自由运行的 32 位周期计数器，挂 MMIO `0xFFFF_E000` | ⬜（P5 的前置） |
| `doc/dma-design.md` | 本文 | ✅ |

**修改**

| 文件 | 阶段 | 改动 | 状态 |
|---|---|---|---|
| `rtl-design/north_bridge_v2.v` | P0/P1 | 译码收紧到块/槽；改 2 主 10 从（每设备一套完整端口 + owner mux + 违规上报 + owner 锁存） | ✅ `bcb8292`→`1c6dd61` |
| `rtl-design/soc_v2.v` | P0/P1/P2 | 5 块真 RAM；两个主机口；`bus_ctrl_reg` 与 `dma_ctrl` 接线；`irq[7]` 给 DMA | ✅（`dreq` mux 属 P3，⬜） |
| `rtl-design/wide_ram.v`、`ram_win_adapter.v` | P0 | 新增 `INIT` 参数：5 块 RAM 同时综合，程序镜像**只能进 block0** | ✅ |
| `Makefile` | P0 | `rtl_srcs` 加新文件；**汇编器定义上移到规则之前 + 源码→二进制规则** | ✅ |
| `tools/assembler/src/lexer.c` | P0 | `parse_imm` 支持负十六进制/二/八进制字面量（**原来一直是坏的**） | ✅ |
| `tops/dbg/dbg.v` + `tops/dbg/dbg_host.py` | P0（原排 P4） | `RAM_LIMIT` → `0x0000_8000`（§7.7） | ✅ |
| `tools/cproc-qbe-cc/qbe-1.2/myrisc32/emit.c` | P0 | 栈顶 `lui sp, 0x4` | ✅ |
| `legacy/usart/*.c`、`devices/virt-usart-term/*.c` | P0 | 地址搬到顶端负偏移 | ✅（**C 流程未重跑**） |
| `tops/blinky/*.s`、`tops/dbg/prog/*.s`、`test-instr/*.asm` | P0 | 地址改成负偏移 | ✅ |
| 7 个 `test-instr/autotest/run*.sh` | P0 | 源文件清单补新文件；清零循环 16384→4096；汇编前自动重编 | ✅ |
| 13 个引用 `soc.mem.ram.mem[]` 的 tb | P0 | 清零循环改 4096；`mem` = block0，**访问 0x4000 以上要按块分派** | ✅（只改了确实需要的） |
| `test-instr/autotest/README.md` | P0/P1 | 十套套件；DMA 测试分四类；实现要点按新内存图重写 | ✅ |

---

## 13. 一句话版本

**北桥从"1 主 N 从"改成"2 主 N 从"，用排他所有权把每个设备端口分给一个主机；
多块物理分开的 RAM 让 CPU 和 DMA 真的不打架；所有权对内存和外设一视同仁，
所以"DMA 控制外设"不需要任何新逻辑；白名单顺便挡住了 DMA 碰 bootcode、中断控制器
和它自己的寄存器 —— 于是不需要仲裁器。**

内存图的核心是一条性质：**低 32K 放 RAM、高 32K 放 MMIO，正好落在 16 位符号扩展
立即数的 ±32K 里，于是全系统都能用 `r0` 当基址一条指令够到。** 32K 不是上限，
往上扩只是多用一个非 0 基址寄存器。

风险最高的三件事：**①`own` 中途变更撕裂事务（§7.2）；②违规拉停导致 CPU 死等
（§7.3）；③外设有写副作用，而"一笔传输恰好一次写"只是 FSM 的巧合（§7.10）。**
前两条在 P1 就要有对应的 tb，"恰好一次写"在 P2 就要有计数从机看着。
