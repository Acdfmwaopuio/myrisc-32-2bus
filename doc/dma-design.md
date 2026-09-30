# MyRISC-32 DMA 设计计划

> 目标：用「CPU 写一组寄存器 → 启动 → DMA 自己搬 → 搬完触发中断」的方式，把一个
> 波形数组从内存搬到 GPIO，**CPU 在搬运期间去干别的事**。
>
> 状态：**P2 原型已落地**——`rtl-design/dma_ctrl.v` 已实现并综合通过（0 BSRAM，
> 368 FF），`test-instr/autotest/dma_tb.v`（54 项）全绿，实测 **6.00 拍/次传输**。
> 步长是 32 位补码（`-1 = 0xFFFF_FFFF`），所以固定 / 自增 / 倒序 / 跨步采样都只是
> 往 `SRC_INC` / `DST_INC` 里写不同的值。
> **P0（内存图）/ P1（北桥 2 主 N 从）/ P3（中断）/ P4 都还没做**，所以 DMA 目前
> 还接不进 soc：它是在组件级用小译码器单独验的。本文其余部分仍是设计参照。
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

```
1. CPU 把 114 个 4 字节样本写进 RAM1（此时 RAM1 归 CPU）
2. CPU 把 RAM1 和 GPIO 的所有权交给 DMA（写 OWN 寄存器）
3. CPU 配置 DMA：SRC = RAM1 基址，DST = GPIO 地址，LEN = 114，宽度 4 字节，
   src 自增、dst 固定，然后写 CTL 启动
4. CPU 去干别的（跑一个计数循环）
5. DMA 搬完 → 置 done 位 + 触发中断
6. ISR：清 done → 收回所有权 → 继续
```

**验收标准（三条，缺一不可）**：

| # | 判据 | 怎么测 |
|---|---|---|
| A | 功能对：GPIO 上出现 114 个样本的正确序列 | 仿真里记 GPIO 写事件序列，与 RAM1 内容逐字比对 |
| B | **并发真**：搬运期间 CPU 的计数循环拍数与不启动 DMA 时**完全相同** | 同一程序跑两组，比较计数器值（§9.2） |
| C | 失败不卡死：CPU 访问 DMA 拥有的设备时**不能永久死等** | 违规测试（§9.3） |

判据 B 是这个设计的灵魂。如果做不到 B，那"把内存切成 4 个设备"就白切了。

---

## 1. 已定的决策（本文的前提）

这些是设计讨论里已经定下来的，下面的方案都建立在其上；要改的话先说，因为改一条
会连带动好几节。

| # | 决策 | 理由 |
|---|---|---|
| D1 | 内存 = **4 块真 RAM**（各自独立的 BSRAM 例化，不是一块 RAM 切 4 个逻辑口） | 只有物理分开，CPU 和 DMA 才可能真并行（判据 B） |
| D2 | 系统内存 16KB，每块 4KB | 用户指定 |
| D3 | RAM0 = bootcode，**硬连线归 CPU**；RAM1-3 可配置归 DMA | bootcode 与 DMA 区结构隔离，白名单不依赖配置 |
| D4 | 地址低 4KB 放 bootcode，其余 64KB 内放 MMIO，RAM1-3 放 64K+ | 用户指定 |
| D5 | 所有权是**排他**的：一个设备此刻只能归 CPU 或 DMA | 排他 → 设备端口只需 2:1 mux → **不需要仲裁器**（§2.2） |
| D6 | 所有权由**北桥上的寄存器**配置，CPU 写 | 用户指定 |
| D7 | 所有权模型同时充当 DMA 的**地址白名单** | DMA 物理上够不到 bootcode / 中断控制器 / 自己的寄存器 |

### 还没定、但会挡路的（§11 汇总）

| # | 待定 | 影响的阶段 |
|---|---|---|
| Q1 | C 运行时的栈放哪（`emit.c` 现在写死 `lui sp, 0x10`） | P0 |
| Q2 | RAM1-3 连续 12KB 还是三个孤立 64K 窗口 | P0 |
| Q3 | 违规响应：返回错误事务 + 粘滞位，还是别的 | P1 |
| Q4 | GPIO 是否加宽（现在只有 1 位） | P2 / 场景 |
| Q5 | 一次性 vs cyclic（自动重装循环输出） | P2 |

**Q1 必须先答**：`tools/cproc-qbe-cc/qbe-1.2/myrisc32/emit.c:506` 的 crt0 是
`lui sp, 0x10`（sp = 0x10000，向下生长）。在 D4 的内存图下这会直接长进 MMIO 区。
本文 §3.3 给了三个解法，我推荐 A。

---

## 2. 总体架构

### 2.1 结构图

```
        主机口 0 (CPU / DM)              主机口 1 (DMA)
              |                              |
    +---------+------------------------------+---------+
    |        北桥：按 own[i] 做设备端口的 2:1 mux        |
    +--+---------+---------+---------+---------+-------+
       |         |         |         |         |
     RAM0      RAM1      RAM2      RAM3     外设侧
    (4KB)     (4KB)     (4KB)     (4KB)   ic/uc1/gpio/
     恒CPU    own[1]    own[2]    own[3]  dma_reg/bus_reg
                                           各自的 own 位
```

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

对比一下：如果 4 块 RAM 是"一块 RAM 的 4 个逻辑口"（D1 的旧方案），CPU 访问 RAM0 与
DMA 访问 RAM1 仍然争**同一个 BSRAM 口**，就必须额外写一个 RAM 口仲裁器，而且判据 B
必然不成立。**D1 的全部价值就在这里。**

> ⚠ **唯一会破坏这个结论的操作**：CPU 在 DMA 有事务在飞的时候改写 `own[i]`。
> 端口 mux 是组合的，`own` 一变就会把飞在半路的事务换到另一个主机的应答上。
> 修法见 §7.2。

### 2.3 单口 RAM 的真相，要说清楚

即使有了 4 块 RAM，下面这些**仍然**是串行的，不要抱幻想：

- CPU 自己的取指和数据访问都走主机口 0，一笔一笔来（本来就是）；
- CPU 访问 RAM1 而 DMA 也归 RAM1 → 不可能发生（排他）；
- **CPU 想读 DMA 正在搬的缓冲区 → 做不到，会违规**。要做"边搬边算"只能用
  乒乓：RAM1 给 DMA 写、RAM2 给 CPU 读，然后交换所有权 —— 也就是把 §0 那套
  "填 → 交 → 启动 → 完成 → 收回"在缓冲区间轮着做一遍。

所以判据 B 能成立的确切表述是：**CPU 的代码/栈/全局量都在 RAM0，DMA 在 RAM1-3 里
搬，两者用不同的 RAM，所以互不拖慢。** 这是有条件的并行，不是无条件并行。

---

## 3. 内存图与地址译码

### 3.1 统一规则

**`addr[31:16]` = 窗口号，`addr[15:12]` = 窗口内的 4KB 槽号。**

| 地址范围 | 窗口.槽 | 内容 | 大小 | 归属 |
|---|---|---|---|---|
| `0x0000_0000 - 0x0000_0FFF` | 0.0 | **RAM0 = bootcode**（复位向量在 0x0） | 4KB | 恒 CPU |
| `0x0000_1000 - 0x0000_FFFF` | 0.1 - 0.F | **低位 MMIO** | 60KB | 恒 CPU（GPIO 除外） |
| `0x0001_0000 - 0x0001_2FFF` | 1.0 - 1.2 | **RAM1 / RAM2 / RAM3** | 12KB | `own[1..3]` |
| 其余 | — | 未分配 → `rdata=0, done=1, ready=1` | — | — |

（这是 Q2 我推荐的"连续 12KB"方案。若选"三个孤立 64K 窗口"，改成
`0x1_0000 / 0x2_0000 / 0x3_0000`，译码用 `addr[31:16]` 选块，其余不变。）

### 3.2 MMIO 槽内布局（**低 12 位偏移保持不变**，软件改动最小）

| 偏移 | 设备 | 原地址（迁移前） |
|---|---|---|
| `0x1000 - 0x13FF` | `intr_ctrl` | `0x1_0000` |
| `0x1400 - 0x17FF` | `usart1` | `0x1_0400` |
| `0x1800 - 0x1BFF` | `gpio` | `0x1_0800` |
| `0x1C00 - 0x1C1F` | **DMA 引擎寄存器** | 新增 |
| `0x1C20 - 0x1C3F` | **总线控制寄存器（OWN / PERR）** | 新增 |
| `0x2000 - 0xFFFF` | 空（留给以后加设备，译码不用改） | — |

子译码：MMIO 区用 `addr[11:10]`（和现在一样），新增的两个块用 `addr[7:5]` 再分。

**保持低 12 位偏移的收益**：`gpio_blink.s` 只要 `lui r10, 0x10` → `lui r10, 0x1`
（`addi r10, r10, 0x800` 不动），C 头文件的 `0x10400` → `0x1400`。就这些。

### 3.3 强制性的译码收紧

现在 `mem_sel = req_addr[31:16] == 0`（`north_bridge_v2.v:68`），因为老 RAM 是 64KB
正好填满窗口 0。新图下 RAM0 只有 1024 字（`AW=10`），RAM 会忽略 `addr[31:10]`，
**所以 `0x4000` 会镜像进 RAM0**。

- RAM0 译码必须写成 `addr[31:12] == 0`（等价于窗口0.槽0）；
- MMIO 必须是 `addr[31:16]==0 && addr[15:12]!=0`；
- RAM1-3 必须是 `addr[31:16]==1 && addr[15:14]==0` 且槽号 `!= 3`。

### 3.4 每块 RAM 的参数

```verilog
wide_ram        #(.AW(10)) ram0 (...);   // 1024 字 = 4KB
ram_win_adapter #(.AW(10)) mem0 (...);   // 窗口语义适配器，四份
```

**BSRAM 预算**：`/tmp/ramwrap.json`（AW=14 的宽 RAM 聚焦综合实测）显示 16384 字用
**32 块 SP**。1024 字 × 32 位 = 32768 bit，一块 18Kb 装不下 → **每块 RAM 用 2 块**，
4 块共 **8 块**。相比现在的 32 块**释放 24 块**。

### 3.5 软件侧连带改动（P0 的清单）

| 文件 | 改动 |
|---|---|
| `tops/blinky/gpio_blink.s:16` | `lui r10, 0x10` → `lui r10, 0x1` |
| `tops/dbg/prog/blink_2x.s:22` | 同上 |
| `tops/blinky/pico_top.v:5`、`tops/dbg/pico_dbg_top.v:13` | 注释里的 `0x0001_0800` → `0x0000_1800` |
| `devices/usart/*.c`（3 个文件） | `0x10400` → `0x1400` |
| `doc/assembly_syntax.md:437` | "外设基址 0x10000" → `0x1000` |
| `tools/cproc-qbe-cc/qbe-1.2/myrisc32/emit.c:506` | **栈顶，见 Q1** |
| 各 tb 的 `for (k=0;k<16384;...)` 清零循环 | 降到 1024，且要按 `addr[13:12]` 分派到 4 个实例 |
| `tops/dbg/dbg.v:73` `RAM_LIMIT` | 见 §7.7 |

**tb 层次路径的改动是 P0 最大的一块工作量**。现在所有 tb 都写死
`soc.mem.ram.mem[字地址]`（例如 `test-instr/autotest/mem_tb.v:105`、`tb.v` 里的
`ramb()`）。四块 RAM 之后必须变成按 `addr[13:12]` 分派，例如：

```verilog
// 建议在每个 tb 里放一份（不要放 rtl-design，tb 专用）
function [31:0] memw;
   input [15:0] a;                       // 字节地址
   begin
      case (a[13:12])
        2'd0: memw = soc.mem0.ram.mem[a[11:2]];
        2'd1: memw = soc.mem1.ram.mem[a[11:2]];
        2'd2: memw = soc.mem2.ram.mem[a[11:2]];
        2'd3: memw = soc.mem3.ram.mem[a[11:2]];
      endcase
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

### 4.1 DMA 引擎寄存器（基址 `0x0000_1C00`）

| 偏移 | 名字 | 位 | 语义 | 复位值 |
|---|---|---|---|---|
| `+0x00` | `SRC` | `[31:0]` | 源基址（**字节**地址，第一次读的就是它） | 0 |
| `+0x04` | `DST` | `[31:0]` | 目标基址（字节地址，第一次写的就是它） | 0 |
| `+0x08` | `LEN` | `[31:0]` | 传输**次数**（不是字节数） | 0 |
| `+0x0C` | `CTL` | `[0]` | `en`：写 1 启动；写 0 中止 | 0 |
| | | `[1]` | `irq_en`：完成时是否拉中断 | 0 |
| | | `[2]` | `cyclic`：一轮结束自动重装（Q5） | 0 |
| | | `[4:3]` | `width`：0=1B，1=2B，2=4B | 0 |
| | | `[7:5]` | 保留，读 0 | 0 |
| `+0x10` | `STAT` | `[0]` | `busy`（只读） | 0 |
| | | `[1]` | `done`（**W1C**，写 1 清） | 0 |
| | | `[2]` | `err`（**W1C**，被总线拒绝时置） | 0 |
| | | `[3]` | `err_kind`（只读）：0=DMA 被总线拒绝 | 0 |
| `+0x14` | `SRC_INC` | `[31:0]` | 每次传输后加到 `SRC` 上的**补码**步长（字节） | 0 |
| `+0x18` | `DST_INC` | `[31:0]` | 同上，加到 `DST` 上 | 0 |
| `+0x1C` | — | | 保留 | 0 |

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

### 4.2 总线控制寄存器（基址 `0x0000_1C20`）

| 偏移 | 名字 | 位 | 语义 |
|---|---|---|---|
| `+0x00` | `OWN` | `[0]` | RAM0：**硬连线 0，只读** |
| | | `[1]` | RAM1：1 = 归 DMA |
| | | `[2]` | RAM2：1 = 归 DMA |
| | | `[3]` | RAM3：1 = 归 DMA |
| | | `[4]` | GPIO：1 = 归 DMA |
| | | 其余 | 保留，读 0 |
| `+0x04` | `PERR` | `[3:0]` | 最近一次违规的设备号（0-8，见 §5.1） |
| | | `[4]` | 违规方是 DMA |
| | | `[5]` | 违规方是 CPU/DM |
| | | `[6]` | 违规的是内存设备 |
| | | `[15]` | `valid`：至少发生过一次违规（**W1C**） |

`OWN` 的复位值 = **全 0（全归 CPU）**。这是一个安全缺省：上电后 CPU 能碰所有东西，
要并行必须显式配置。反过来（默认给 DMA）会让上电就进违规。

---

## 5. 模块划分

### 5.1 设备端口编号（`perr_dev` 和 tb 里都用这套）

| 号 | 设备 | 可否归 DMA |
|---|---|---|
| 0 | RAM0 | ❌ 恒 CPU |
| 1 | RAM1 | ✅ `own[1]` |
| 2 | RAM2 | ✅ `own[2]` |
| 3 | RAM3 | ✅ `own[3]` |
| 4 | intr_ctrl | ❌ |
| 5 | usart1 | ❌ |
| 6 | gpio | ✅ `own[4]` |
| 7 | dma_ctrl | ❌（DMA 不能改自己） |
| 8 | bus_ctrl_reg | ❌（DMA 不能改所有权） |

### 5.2 新增 `rtl-design/bus_ctrl_reg.v`

只管 OWN / PERR 两个寄存器。**故意做成独立小模块**，这样它能像
`test-instr/autotest/intr_ctrl_tb.v` 那样脱离 CPU 单独测。

```verilog
module bus_ctrl_reg #(parameter data_digits = 32) (
   input             clk, rst,

   // 总线从机口（北桥掩码后的窗口内偏移）
   input             req_valid,
   input             req_we,
   input [31:0]      req_addr,
   input [31:0]      req_wdata,
   output reg [31:0] req_rdata,
   output            req_ready,     // 恒 1（单周期从机）
   output            req_done,      // = req_valid

   // 配置输出：给北桥
   output reg [4:0]  own,           // [0] 恒 0

   // 违规上报：来自北桥的端口 mux
   input             perr_set,
   input [3:0]       perr_dev,
   input             perr_is_dma,
   input             perr_is_cpu
);
```

要点：

- `own[0]` 恒 0 —— 写入时忽略 `req_wdata[0]`，读回也是 0。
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
   output wire       busy            // 给软件/调试看
);
```

**FSM（正文由你实现，这是骨架和取值）**：

```
                 CTL.en=1 && LEN!=0
   S_IDLE ─────────────────────────────► S_RD
     ▲                                    │ 发读事务到 SRC
     │                                    ▼
     │                            (等 m_req_ready → 抬 valid → 等 done)
     │                                    │ 锁存 rdata 到 data_temp
     │                                    ▼
     │                                  S_WR
     │                                    │ 发写事务到 DST（byte_en = 全 1 << width 掩码）
     │                                    ▼
     │                            (等 m_req_ready → 抬 valid → 等 done)
     │                                    │
     │                         count+1 == LEN ?
     │                                    ├── 否 → 回 S_RD（SRC += SRC_INC，DST += DST_INC）
     │                                    └── 是 → S_DONE
     ▼                                    │
   S_DONE ◄────────────────────────────────┘
     置 STAT.done=1；若 cyclic 则重装指针回 S_RD，否则回 S_IDLE
```

**三条硬性要求**：

1. **每个事务都要完整走一遍握手**（`等 ready → 抬 valid → 等 done → 撤 valid`）。
   撤 valid 之后到下一个事务的"等 ready"可以合并，但**相邻两个事务不能重叠**。
2. **`m_req_valid` 必须持有到 `m_req_done`**，和 CPU 的微码一样。中途撤掉会让
   `ram_win_adapter` 的 FSM 卡在半路（`ram_win_adapter.v:134` 是 `S_DONE: if(!req_valid)`）。
3. `perr` 有效 → 立即进 `S_DONE` 并置 `err`，**不要继续搬**。

**性能预期（不是目标，是量级）**：4 字节读（`ram_win_adapter` 对齐读 2 拍）+ 4 字节
写 GPIO（单周期从机 1 拍）+ 握手收尾 ≈ **3-4 拍/次**。114 次 ≈ 400 拍 ≈ 27MHz 下 15µs。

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

// 所有权
input [4:0]       own;

// 违规上报（给 bus_ctrl_reg）
output            perr_set;
output [3:0]      perr_dev;
output            perr_is_dma, perr_is_cpu;

// 从机侧 ×9：每个设备一套完整端口（不再有公共通路 s_addr/s_wdata/...）
output            dev0_valid, ... ;   // 每设备：valid/we/addr/wdata/byte_en
input             dev0_ready, dev0_done;
input [31:0]      dev0_rdata;
```

**实现要点**：

1. 为每个主机做一份独立的地址译码（`h0_sel[8:0]`、`h1_sel[8:0]`）。
2. 每个设备端口：
   ```
   // 谁拥有这个设备，端口就接谁
   dev_i_* = own_of_device_i ? h1_* : h0_*
   dev_i_valid = own_of_device_i ? (h1_req_valid && h1_sel[i])
                                 : (h0_req_valid && h0_sel[i]);
   ```
   设备 0/4/5/7/8 的 `own_of_device` 恒 0（硬连线），只有 1/2/3 和 6 看 `own`。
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
   违例时对该主机返回 `ready=1, done=1, rdata=0`（与 `:117` 未译码地址的行为一致），
   并置 `perr_set`。**被违规拒绝的主机，其设备端口不发 valid。**

### 5.5 接线（`rtl-design/soc_v2.v`）

```
cpu (主机口 0) ──┐
                 ├─ dbg_stop mux（现有，:86-90）──► h0 ──┐
dm  (主机口 0) ──┘                                      ├─ 北桥 ── 9 个设备端口
dma_ctrl (主机口 1) ────────────────────────────────────┘
```

- 4 个 `ram_win_adapter #(.AW(10))` 例化名建议 `mem0`..`mem3`（**不要**再用 `mem`，
  这样 tb 编译失败得干脆，能立刻发现漏改的地方）。
- `intr_ctrl` 的地址掩码 `{22'h0, s_addr[9:0]}`（`:173`）不变 —— 它在新基址
  `0x1000` 下窗口是 `0x1000-0x13FF`，低 10 位仍然对得上。
- 中断线：`assign nb_irq_lines = {dma_irq, uc1_tx_ready, uc1_rx_req, exti};`
  （`:234-235`）。那个 `{...}` 是 **8 位**（`exti` 是 5 位），所以 `irq[7]` 是唯一的
  空位，正好给 DMA。**DMA 的中断号是 7**，ISR 入口表项在 `intr_ctrl` 偏移
  `0x20 + 4*7 = 0x3C` → 绝对地址 **`0x103C`**。

---

## 6. CPU / 微码要改什么

**结论：一行都不用改。**

DMA 寄存器就是普通内存映射寄存器，`lw` / `sw` 直接访问。启动就是一次 `sw`。
这是刻意的设计目标：**DMA 不新增指令、不新增寻址模式、不动微码。**

唯一要新增的"软件约定"是中断：DMA 完成中断走 `intr_ctrl` 的 irq7，所以：

- 初始化时写 `isr_addr[7]`（`0x103C`）指向 ISR 入口；
- 写 `isr_en`（`0x1004`）的 bit7 使能；
- 写 `isr_trig_type`（`0x1008`）的 bit7 选**电平触发**（DMA 的 irq 是电平）；
- ISR 里必须清 `STAT.done`（W1C）**和** `intr_ctrl` 的 `irqs`（`0x100C` W1C，
  `intr_ctrl.v:111` 是 `irqs <= ~req_wdata & irqs`）。

> ⚠ 这两个清除是**两个不同的寄存器**，漏一个会让中断反复触发。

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
// 每设备 2 个 FF，9 个设备 = 18 个 FF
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

### 7.7 `dbg.v` 的 `RAM_LIMIT` 要改

`tops/dbg/dbg.v:73` 是 `RAM_LIMIT = 32'h0001_0000`，语义是"RAM = 低 64K 的单一上界"。
新图下 RAM 是**两段不连续的**（`0x0-0xFFF` 和 `0x1_0000-0x1_2FFF`），单一上界表达不了。
建议改成复用北桥的译码结果（"这笔事务是不是内存设备"），而不是自己再算一遍 ——
`dbg.v:61` 的注释已经抱怨过"不自己查一遍就会静默失败"。

连带：`tbs/dbg-tb.v:260` 断言 `0x0001_0000` 是坏地址（`ST_BAD_ADDR`），新图下
它正好是 **RAM1 的起点**，这个用例的语义直接反转，必须重写。

### 7.8 单口 RAM 的边界（重复一次，因为它决定判据 B）

DMA 只能碰 RAM1-3 和 GPIO。**RAM0 里的东西（代码、栈、全局量）DMA 一律碰不到**，
所以所有 DMA 缓冲区必须在 RAM1-3。反过来，这也意味着 CPU 的取指和数据访问永远
落在 RAM0，和 DMA 用不同的物理 RAM —— 判据 B 才能成立。

---

## 8. 分阶段实施计划

每个阶段都**独立可回归**。不要跳阶段，尤其是 P0 必须在 P1 之前绿掉。

### P0：内存图搬迁（无 DMA）

**改**：`rtl-design/wide_ram.v`（AW）、新增 4 份例化、`north_bridge_v2.v` 的译码、
`rtl-design/soc_v2.v`、§3.5 列出的全部文件、约 10 个 tb 的层次路径。

**验收**：**PR 里所有既有回归全绿**，且一个字节的测试内容都没改（只改地址和路径）。

```bash
for s in run.sh run_mem.sh run_br.sh run_jmp.sh run_muldiv.sh run_intr_cpu.sh run_ramwin.sh; do
    bash test-instr/autotest/$s || echo "FAIL $s"
done
make build && vvp /tmp/a.out
make jal-tb
make dbg-sim
```

**这一阶段的产物是"干净的新地基"**，风险全在机械改动上，没有新逻辑。单独提交。

### P1：北桥 2 主 N 从 + OWN / PERR（还是没有 DMA）

**改**：`north_bridge_v2.v`（两主机口 + 端口 mux + 违规响应 + per-device owner 锁存）、
新增 `rtl-design/bus_ctrl_reg.v`、`soc_v2.v` 接线。DMA 主机口临时接常量 0。

**验收**：新增 `test-instr/autotest/owner_tb.v`（照 `intr_ctrl_tb.v` 的写法，
**不跑 CPU**，直接驱动两个主机口）：

1. 复位后 `own=0`，两个主机都能读 RAM0（h1 读 RAM0 应违规）；
2. 写 `OWN[1]=1` 后，h1 能读写 RAM1，h0 访问 RAM1 → **拿到 done=1/rdata=0 且不卡死**，
   `PERR.valid=1`、`PERR[3:0]=1`、`PERR[5]=1`；
3. h1 访问 RAM0 / intr_ctrl / bus_ctrl_reg → 违规，`PERR[4]=1`；
4. **`own` 事务中途变更**：h1 读 RAM1 时把 valid 拉起，然后在 done 之前写 `OWN[1]=0`，
   事务仍须正确完成（§7.2 的锁存生效）；
5. `PERR` 的 W1C；`OWN` 写 bit0 无效（读回 0）。

### P2：DMA 引擎本体（不接中断）

**改**：新增 `rtl-design/dma_ctrl.v`，`soc_v2.v` 把主机口 1 接上。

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

### P3：中断 + 软件端到端

**改**：`soc_v2.v` 的 `nb_irq_lines` 接 `irq[7]`；新增 `tops/dbg/prog/dma_wave.s`
（或 `tops/blinky/` 下的版本）。

**验收**：新增 `test-instr/autotest/dma_intr_tb.v`（或扩 `intr_cpu_tb.v`）：

1. ISR 入口 `0x103C` 被正确跳转；
2. ISR 里同时清 `STAT.done` 和 `intr_ctrl` 的 `irqs`（漏一个 → 反复进 ISR，
   这一条必须显式测）；
3. **判据 A**：GPIO 写事件序列 == 预期波形；
4. **判据 B**：见 §9.2。

### P4：收尾

- `tops/dbg/dbg.v` 的 `RAM_LIMIT` 改成按设备译码（§7.7）；
- `tbs/dbg-tb.v:260` 的用例重写；
- `debug_stop` 冻结 DMA（§7.6）；
- `doc/` 里的内存图文档同步（`doc/abi.md` 若含地址也要改）；
- 更新本文的"状态"行。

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

故意让 CPU 在 DMA 忙时去读 RAM1：

- 必须拿到 `done=1`（不能超时）；
- 读回值 0；
- `PERR` 记录正确；
- **CPU 继续往下跑**（程序里紧接着写一个"我还活着"的标志字，tb 检查它）。

这条测试的价值在于：它把"死等"这种最难查的故障变成了一个二值断言。

---

## 10. 资源预算

| 项 | BSRAM（18Kb 块） | 说明 |
|---|---|---|
| 现在（AW=14 单块 64KB） | 32 | `/tmp/ramwrap.json` 实测 |
| P0 之后（4 × AW=10） | **8** | 每块 1024×32 = 2 块 |
| DMA + bus_ctrl_reg | 0 | 纯寄存器 |
| **合计** | **8** | **净释放 24 块** |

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
| Q1 | C 运行时栈放哪？`emit.c:506` 是 `lui sp, 0x10`（0x10000，向下长） | **RAM3 归 CPU 当栈/堆，RAM1/RAM2 做乒乓**，`emit.c` 改 `lui sp, 0x13`（0x13000）。这样"栈永远不归 DMA"是结构性保证，不靠软件自律 | P0 |
| Q2 | RAM1-3 连续 12KB 还是三个孤立 64K 窗口 | 连续（`0x1_0000-0x1_2FFF`），CPU/DMA 都能把 12KB 当一个缓冲区走指针 | P0 |
| Q3 | 违规响应 | 返回 `done=1/rdata=0` + 粘滞 PERR + DMA 中止置 err（理由见 §7.3） | P1 |
| Q4 | GPIO 加宽？现在 `gpio_reg.v` 的 `odr` 只有 1 位，写 4 字节只有 bit0 有用 | 若目标是"多位并行波形"必须先加宽（连带 `tops/*/ .cst` 引脚）；若只是单比特翻转序列则不用 | P2 |
| Q5 | 一次性 vs cyclic | v1 先做一次性，`CTL[2]` 位预留；cyclic 是波形输出的真正理由，但可以 P2 之后再补 | P2 |
| Q6 | `debug_stop` 要不要冻结 DMA | 要（§7.6），v1 至少写进文档 | P4 |

---

## 12. 文件清单

**新增**

| 文件 | 说明 |
|---|---|
| `rtl-design/bus_ctrl_reg.v` | OWN / PERR 寄存器（§5.2） |
| `rtl-design/dma_ctrl.v` | DMA 引擎（§5.3） |
| `test-instr/autotest/owner_tb.v` | 所有权 + 违规 + 中途变更的组件级 tb（P1） |
| `test-instr/autotest/run_owner.sh` | 上述的回归入口（照 `run_ramwin.sh` 写） |
| `test-instr/autotest/dma_tb.v` | DMA 引擎组件级 tb（P2） |
| `test-instr/autotest/run_dma.sh` | 同上 |
| `test-instr/autotest/dma_intr_tb.v` | 中断 + 判据 A/B/C（P3） |
| `test-instr/autotest/run_dma_intr.sh` | 同上 |
| `tops/blinky/prog/dma_wave.s` | 端到端波形程序（P3） |
| `doc/dma-design.md` | 本文 |

**修改**

| 文件 | 阶段 | 改动 |
|---|---|---|
| `rtl-design/north_bridge_v2.v` | P0/P1 | 译码收紧；改 M 主 N 从 |
| `rtl-design/soc_v2.v` | P0/P1/P2/P3 | 4 块 RAM；两主机口；DMA 接线；irq7 |
| `rtl-design/wide_ram.v` | P0 | 例化参数 AW=10（模块本体不用改） |
| `Makefile` | P0 | `rtl_srcs` 加新文件；tb 目标 |
| `tops/*/Makefile`、`tops/*/*.v` | P0 | 地址注释 + `.s` 地址 |
| `tops/dbg/dbg.v` | P4 | `RAM_LIMIT` → 设备译码 |
| `tools/cproc-qbe-cc/qbe-1.2/myrisc32/emit.c` | P0 | 栈顶（Q1） |
| `devices/usart/*.c`、`doc/assembly_syntax.md` | P0 | 地址搬迁 |
| 约 10 个 tb | P0 | `soc.mem.ram.mem[]` → 四块分派 |

---

## 13. 一句话版本

**北桥从"1 主 N 从"改成"2 主 N 从"，用排他所有权把每个设备端口分给一个主机；
4 块物理分开的 RAM 让 CPU 和 DMA 真的不打架；所有权的白名单顺便挡住了 DMA 碰
bootcode 和它自己的寄存器 —— 于是不需要仲裁器。**

风险最高的两件事：**①`own` 中途变更撕裂事务（§7.2）；②违规拉停导致 CPU 死等
（§7.3）。** 这两条在 P1 就要有对应的 tb，不要留到 P3。
