# MyRISC-32 硬件在线调试系统设计思路

> 目标：一块固定的 bitstream 上，通过一条双向通信总线**在线下载微码与数据、导出 RAM 与寄存器状态、并按微码步/指令步受控执行**，不再为每次微码或程序改动重新综合。
>
> 状态：**P2 已上板验通**。`tops/dbg/dbg.v`（调试模块 DM）与 `rtl-design/soc_v2.v`
> 里的 `` `ifdef DBG `` 块已经落地，并在 iverilog 里端到端自查通过（`make dbg-sim`，54 项）；
> 板级顶层 / 约束 / 主机脚本都在 `tops/dbg/` 下 —— **停机 → 流式下载程序到 RAM →
> 复位从头跑起来**这条最小闭环已在 Tang Nano 20K 上跑通（`tops/dbg/dbg_host.py`，18 项，
> 硬件上一次重传都没用到）；交互式主机终端是 `tops/dbg/myrisc32-none-abi-dbg.py`。
> **P3（停机改时钟使能 / 断点 / 单步 / 读改写 CPU 状态 / 流式读）已实现并跑通仿真**：
> `make dbg-sim` 98 项全过（0-97），autotest 的 IPC 表与改之前**逐字节一致**，
> 其余 12 支 `run_*.sh` 回归全 PASS。协议见 §2.3，实现见 §3.1b / §3.4 / §3.5 / §3.7，
> 逐条对照见 §6 的 P3.0–P3.4。**待上板综合**。
> **P3.5（调试控制台：程序用 CSR 15 打字符，经调试口显示在主机终端）已实现并跑通仿真**
> （`make dbg-sim` 103–108 项；`CAPS` 加 bit12、版本 0.4）；见 §3.8。同样待上板。
> 微码热更新（P4）仍是设计。文中未标"已实现"的部分以现有 RTL 为准。
>
> 延伸阅读：`doc/debug-system-mcu-bridge.md` —— 用 MCU（MicroPython）作调试中介、
> 以 SPI/并行链路替代 UART 的方案分析，以及 FPGA/MCU 的职责再划分。

---

## 0. 先把"不需要重新综合"说准确

"不重综合"有两种含义，必须区分：

| 含义 | 是否能做到 | 说明 |
|------|-----------|------|
| 改**微码**不重综合 | ✅ 可以 | 前提是把 `mcode` / `opcode_entries_map` 从只读初值存储改成**可写 BRAM**，由调试器写入（**尚未实现**，见 §3.3 / P4） |
| 改**程序镜像**（RAM 内容）不重综合 | ✅ 可以 | 前提是调试器能作为**总线主机**写内存（现在程序靠 `virt_sram.v` 的 `$readmemh` 在综合时烧进去）。**已实现、仿真里已闭环**，见 §3.2 / §6 P2 |
| 改**RTL**不重综合 | ❌ 不可能 | 调试基础设施本身要一次性加进去；但加完之后，日常迭代只动微码和内存 |

所以真正的工作模式是：

```
一次性：加调试模块 + 可写微码 RAM ──► 综合一次
之后：  mcode_srcs → mcode_packer → 主机下载 ──► 直接跑（秒级）   ← 微码热更新，尚未实现
        汇编 → hex → 主机下载到 RAM ──► 直接跑（秒级）           ← 已实现（仿真已验，待上板）
```

这会把现在"改一个微码字 → 重跑 yosys/nextpnr → 烧板"的分钟级循环压到秒级，是这套系统最大的收益。

---

## 1. 总体架构

```
                         PC 主机 (mrdb)
                              │  USB / UART,  帧协议 + 校验和 + 重传
                              ▼
┌───────────────────────────────────────────────────────────────┐
│ FPGA (tops/dbg/pico_dbg_top / soc_v2)                          │
│                                                                │
│  dbg_rx ──► dbg (DM)                                           │
│                ├─ 命令状态机 / 帧解析            ← 已实现        │
│                ├─ 总线主机 (读/写 RAM，流式下载)  ← 已实现        │
│                ├─ 停机控制 (debug_stop → CPU 时钟门控) ← 已实现  │
│                ├─ 断点比较器 (PC / 总线地址)      ← 待做         │
│                ├─ 单步控制器                      ← 待做         │
│                ├─ 微码写口 (mcode/oem)            ← 待做         │
│                └─ CPU 状态口 (PC / regA / 状态回读) ← 待做        │
│                                                   │            │
│   cpu ◄── clk|debug_stop ──req──► [总线 mux] ──► north_bridge ──► hsb_ram / usart / intr_ctrl
│                                        ▲                       │
│                                        └── DM 作为第二主机 ─────┘
└───────────────────────────────────────────────────────────────┘
```

四个关键接口，全部是**加性改动**，不动现有微码语义：

1. **停机口**：DM 拉高 `debug_stop`，`soc_v2` 里把 `cpu` 的时钟换成 `clk | debug_stop`
   （**掐时钟，不是拉复位、也不是逻辑冻结**，见 §3.1）
2. **总线口**：DM 作为第二主机接入 `north_bridge`，CPU 停时独占总线（见 §3.2）
3. **微码口**：`mcode` / `oem` 增加写端口（见 §3.3）
4. **状态口**：`regf` 已有 `regA/regV` 调试读口可直接复用；再加 PC/mpc/opcode 回读（见 §3.4）

> 命名：最早的稿子里 DM 叫 `dbg_module`、UART 叫 `dbg_uart`、停机信号叫 `dbg_stall`；
> 实际落地的是**一个文件** `tops/dbg/dbg.v`、模块名 `dbg`（UART 复用 `devices/std-uart` 的
> 两个引脚级实现，没有另写 `dbg_uart`），停机信号叫 `debug_stop`。
> 文件名用 `dbg.v` 而不是 `dbg_top.v`：本仓库里 `_top` 专指板级顶层
> （`pico_top` / `pico_dbg_top` / `uart_mem_top`），而 DM 是被 `soc_v2` 例化的外设，不是顶层。
> 本文档下面混用这几个名字，指的是同一个东西。

---

## 2. 传输层：一条双向字节流总线

### 2.1 物理层

- **独立调试 UART**，不要复用 SoC 里的 `usart1`。理由：调试通道必须在 CPU 停机、甚至 CPU 被跑飞时依然可用，不能依赖 CPU 去读写串口寄存器。
- 板级前提（**已解决**）：`tops/uart-mem/uart_mem.cst` 已经实测打通 —— 板载调试器的 UART 通道对应
  **`dbg_rx` = pin 70 / `dbg_tx` = pin 69**，和 `tops/uart-test` 用的是同一对脚。
  顶层的活也已经做掉：`tops/dbg/pico_dbg_top.v` + `dbg.cst`，接线是
  `clk 4 / rst 88 / dbg_rx 70 / dbg_tx 69 / gpio[7:0] 79/86/49/55/48/51/54/56 / uart1_rx 74 / uart1_tx 73 / led[0..3] 15..18`。
  顺带记一条踩过的：`tops/blinky/pico.cst` 里的 `rst = pin 87` 是错的（`tops/uart-test/uart_test.cst`
  注释里写了"外壳被反复复位"），官方验证过的是 **88**，新顶层要用 88。
- 波特率要按**真实的 `cpu_clk`** 算。`tops/dbg/pico_dbg_top.v` 现在**默认 27MHz 直连**
  （与 `tops/blinky`、`tops/uart-mem` 一致），`RELOAD=233`（115200）；
  13.5MHz 下的整数分频：115200 → `RELOAD=116`（+0.16%），**500 kbaud → `RELOAD=26`（零误差）**。
  调试链路的位周期在 RTL 里是 `dbg_reload` 参数（见 `soc_v2.v`），仿真传一个小值跑得快。
  ⚠ 27MHz 直连的时序账：nextpnr 报 `soc.cpu_clk` 的 fmax 只有 **21.43MHz**（`cpu_clk` 64.23MHz），
    即按时序分析是超预算的，但板上实测功能正常。根因是 `soc_v2.v` 里 `clk | dbg_stop` 那个
    **门控时钟**在 nextpnr 里成了独立时钟域、还要和 `cpu_clk` 做跨域分析；要更稳应换成时钟使能。
- 吞吐的现实感：64KB 全量 dump 在 115200 下约 5.7s，500 kbaud 下约 1.3s。**瓶颈从来不是波特率**，
  而是"每字一问一答"的主机往返（Python + USB 1~3ms/笔）；所以第一批要做的不是提频，是流式块传输（§2.2）。

### 2.2 帧格式

#### 已实现（沿用 `tops/uart-mem` 那一套，已在板上验证过）

```
请求 10 字节: op(1) │ addr(4,LE) │ data(4,LE) │ sum(1)
响应  6 字节: status(1) │ data(4,LE) │ sum(1)
sum = 帧内除 sum 自身以外所有字节之和 & 0xFF
```

- 帧首收到不属于已知 op 集合的字节就丢掉、留在帧首（重同步），于是线上杂字节会被一个个吃掉。
- **块长度复用 `data` 字段**：`BURST_W` 的 `addr` 是基址、`data` 是长度，所以加流式传输一个字都没改帧格式。
- 流式下载的完整性靠三条互补的机制，不是靠帧级 CRC：
  1. 帧内 `sum` 抓单帧的传输错误；
  2. `BURST_W` 的响应回 `{收到的字节数, 16 位累加和}`，主机跟本地镜像比对 ——
     丢字节会让字节数不足，错字节会让累加和不等；
  3. **整条重发**：`BURST_W` 失败就从基址重发整条，绝不从中间续传（自增地址本身不是幂等的）。
- **为什么暂时不需要 SEQ + CRC16 + ARQ**：当前所有命令都是可整体重发的幂等操作
  （读、写同址同值、整条块写），被噪声毁掉的一帧只会让主机重发、不产生副作用，序号无事可做。
  一旦加入**非幂等**命令（自增地址的续传、读清标志、FIFO 出队），就必须上 `SEQ` 才能区分
  "重传的响应"和"上一笔迟到的响应" —— `tops/uart-mem/test_mem.py` 顶部有一段专门讲这件事的注释。

#### 更远的目标（长链路 + 大量 dump）

```
SOF(7E) │ CMD(1) │ SEQ(1) │ LEN(2,LE) │ PAYLOAD[LEN] │ CRC16(2,LE)
```

- CRC16-CCITT 覆盖 `CMD..PAYLOAD`。
- 停等 ARQ：`SEQ` + 应答帧，主机超时重传。UART 会丢字节，没有重传的调试链路在长时间 dump 时一定会出错。
- 批量操作不要"每字一问一答"，用**流式阶段**：一条命令给出首地址和长度，随后连续发数据帧，DM 内部地址自增，最后回一条带校验结果的应答。

### 2.3 命令集

#### 已实现（`tops/dbg/dbg.v`）

| op | 命令 | 说明 |
|----|------|------|
| `0x00` | `PING` | `data = 0x0011_4514`，链路存活 |
| `0x10` | `LB` | `data = {24'h0, mem[addr]}` |
| `0x20` | `SB` | 写一个字节，`data = {24'h0, 写入值}` |
| `0x30` | `HALT` | 掐停 CPU 时钟（状态保留，可原地继续） |
| `0x31` | `RESUME` | 放开 CPU 时钟，原地继续 |
| `0x32` | `RESET` | CPU 复位并从 PC=0 重新跑 |
| `0x40` | `BURST_W` | `addr`=基址、`data`=长度；随后连续 `len` 个字节，DM 内部地址自增；<br>响应 `data = {字节数[15:0], 累加和[15:0]}` |

状态码：`00 OK / 01 SUM_ERR / 02 BAD_OP / 03 TMO / 04 BAD_ADDR / 05 NOT_HALT / 06 OWN`。

两条硬规则：

- **所有碰总线的命令都要求 `debug_stop == 1`**，否则回 `NOT_HALT` —— 免得主机脚本写错时跟正在跑的 CPU 抢总线。
- **地址能不能用，由北桥的译码表当场判定**（DM 不再自己设一个地址上界，见下）。

#### 内存与 MMIO 平等

DM 挂在**主机口 0**（就是 CPU 那个口，`debug_stop` 时顶替 CPU），所以它和 CPU
有一模一样的访问权：**内存和 MMIO 一视同仁**。

| 地址 | 结果 |
|---|---|
| `0x0000_0000-0x0000_BFFF`（block0 + data1-4，data1-4 各 8K） | `OK` |
| `0xFFFF_8000+` 里**已译码**的 MMIO 槽 | `OK` |
| `0x0000_C000-0xFFFF_7FFF` 空洞 | `BAD_ADDR` |
| MMIO 里**未译码**的槽 | `BAD_ADDR` |
| 译码到了、但设备归 DMA 独占 | `OWN`（与 `BAD_ADDR` 分开报） |

实现上**没有**在 DM 里抄一份地址表 —— 那就是"双份真相"，改内存图时漏改一处
就会退化成"下载成功但不跑"，正是最难查的那类故障（`north_bridge_v2.v` 的
`decode_addr` 那段注释专门警告过）。做法是让北桥多给两根**组合**信号
`h0_nodev` / `h0_viol`，DM 在 `req_done` 那一拍和 `rdata` 一起锁存。
**判定权自始至终只有一份。**

为什么不能只看响应：`decide_resp` 把 `sel==0`（未译码）和 `|viol`（违规）
**合并**成同一个错误事务（`ready=1, done=1, rdata=0`），主机分不清"读到 0"
和"这里根本没东西"。所以要单独出线。

⚠ 代价：**读写外设从此有副作用** —— 读 `usart1` 的 `DATA` 会弹掉 RX FIFO、
写 `intr_ctrl` 的 `+0x10` 会触发软件中断、写 `bus_ctrl` 会改设备所有权。
`LB` / `d m` 不再是"只读无害"的操作。

⚠ `BURST_W` 的语义跟着变了：中途遇到坏地址**不再提前中止**，而是把 `len` 个
字节**收完**、只跳过坏的那几个，最后回 `BAD_ADDR`/`OWN` 且"写成功数" < `len`。
必须收完的理由：主机是一口气把载荷发出来的，DM 若先回响应，剩余载荷会在它
回到 `P_WAIT` 之后被当成**新命令帧的开头**，直接失步。

#### v2 命令集（P3，设计已定）

**形状：一功能一 opcode**（不做 DM 内部寄存器空间）。新命令全部塞进现有的 10 字节帧
—— **帧格式一个字都不改**。凡是"要传很多字"的需求一律走**流式块**
（`BURST_R` 读内存、`REG_DUMP` 读 CPU 状态），而不是把帧加长。

| op | 命令 | `addr` | `data` | 响应 `data` | 说明 |
|----|------|--------|--------|-------------|------|
| `0x00` | `PING` | — | — | `0x0011_4514` | 链路存活 |
| `0x01` | `ID` | — | — | `{caps[15:0], ver_major, ver_minor}` | **能力位**，主机据此判断新命令能不能用 |
| `0x02` | `STAT` | — | — | 状态字（§3.7） | **不碰总线，跑着也能答** |
| `0x10` | `LB` | addr | — | `{24'h0, mem[addr]}` | 读一个字节 |
| `0x11` | `REG_READ` | idx | — | 值 | 读 CPU 状态，`idx` 见 §3.4；`idx ≥ 0x30` 回 `BAD_ADDR` |
| `0x20` | `SB` | addr | val | `{24'h0, val}` | 写一个字节 |
| `0x21` | `REG_WRITE` | idx | val | 写后回读值 | 只对可写项有效；只读项回 `RDONLY`。可写：`0x01-0x0F`（通用寄存器，r0 除外）与 `0x20-0x2F`（CSR）|
| `0x30` | `HALT` | flags | — | 0 | `flags[0]=1` → **同步停机**（跑到下一个指令边界再停，见 §3.5） |
| `0x31` | `RESUME` | flags | — | 0 | 放开（flags 暂未使用） |
| `0x32` | `RESET` | flags | — | 0 | **默认复位后继续跑**（与加调试之前的 `RESET` 一致）；`flags[1]=1` → 复位后停着等主机 |
| `0x33` | `SET_PC` | newpc | — | 0 | 见 §3.4 |
| `0x34` | `STEP` | n | 粒度 | `{停机原因, 实际步数}` | 粒度 0=cycle 1=micro 2=inst；见 §3.5 |
| `0x35` | `RUN_UNTIL` | addr | slot | `{停机原因, 槽号}` | 临时断点，用于 step over |
| `0x36` | `ABORT` | — | — | 0 | 把正在跑的目标停下来。**Ctrl-C 走这条** |
| `0x04` | `CON` | — | — | `{丢弃[15:0], 7'h0, pending, 字符[7:0]}` | **P3.5** 调试控制台：取走程序用 CSR 15 打的一个字符。**读清、非幂等**（§3.8），不碰总线、跑着也能答 |
| `0x40` | `BURST_W` | base | len | `{字节数[15:0], 累加和[15:0]}` | 已实现 |
| `0x41` | `BURST_R` | base | len | 头 6 字节 + `len` 字节载荷 + **2 字节尾 `{status, sum}`** | 内存流式读 |
| `0x42` | `REG_DUMP` | idx | cnt | 头 6 字节 + `cnt*4` 字节 + **2 字节尾 `{status, sum}`** | 一次拉走 `cnt` 个 CPU 状态字（§3.4 的索引连续段），`info registers` / GDB 的 `g` 走这条 |
| `0x50` | `BP_SET` | bp_addr | `{type, flags, slot[15:0]}` | 0 | type: 0=PC 1=数据写 2=数据读 |
| `0x51` | `BP_CLR` | — | slot | 0 | |
| `0x52` | `BP_CTL` | slot | — | 控制字 `{en, type, temp}` | |
| `0x53` | `BP_ADDR` | slot | — | 比较地址 | 与 `BP_CTL` 分开，**不用"高位当空间选择"**那种编码 |

状态码新增：`07 RDONLY`（写只读项）、`08 RUN_TMO`（运行看门狗超时）、`09 ABORT`（主机打断）。
未实现的状态索引/断点槽沿用 `04 BAD_ADDR`。

`ID` 的能力位（`caps`）—— 主机的用途是**说清"这块板子上有什么"**，
免得主机脚本对着旧比特流发新命令然后得一个笼统的失败：

```
bit0 PC 断点      bit1 数据 watchpoint  bit2 SET_PC      bit3 REG_WRITE
bit4 STEP_*       bit5 异步事件上报      bit6 BURST_R     bit7 REG_DUMP
bit8 同步停机     bit9 RESET_ALL(未做)   bit10/11 微码写·微码断点(P4，未做)
bit12 调试控制台（P3.5，§3.8）
```

**P3.5 实现下来 `CAPS = 0x11FF`**（bit0–8 + bit12）。⚠ **能力位只报真的实现了的**：
多报一位就会让主机脚本以为能用，然后在别的地方以奇怪的方式失败 —— 而"读能力位"
本来是主机唯一能提前发现版本不匹配的手段。

**为什么把断点拆成 `BP_CTL` / `BP_ADDR` 两条**：响应帧只有 32 位 `data`，装不下
"控制字 + 32 位地址"，而用 `addr` 的高位去区分"读地址还是读控制"正是 RTL 注释里
（`gpio_reg.v` / `bus_ctrl_reg.v`）反复警告的**松译码**；两条显式命令多花一个 opcode，
换来零歧义，值。

**流式读的方向不对称是必然的**：写方向 DM 收完载荷才回响应，累加和能放在响应头里
（`BURST_W` 现在就是这样）；读方向 DM 一边发一边算，只能把校验和放在**载荷之后**。
所以 `BURST_R` 的响应头只回长度，和校验和分开。

**尾字节是 2 个而不是 1 个**（实现时改的）：`{status, sum}`。原因是中途遇到坏地址时
**头已经发出去了**，改不了 —— 而在流式读里"坏地址"是会真发生的（`BURST_R` 跨过
`0x8000` 那个空洞就会被北桥拒）。只有一个校验字节的话，主机只知道"数据不对"，
不知道"是地址不存在"。带上 status 之后，主机能区分 `OK` / `BAD_ADDR` / `OWN`。
DM 侧的做法是：坏地址的那一个字节补 `0x00`、置粘滞状态，**照常把剩下的发完**，
最后在尾字节里报出来（同 `BURST_W` "不提前中止"的理由：主机在等固定长度的载荷，
少发一个字节它就永远等下去）。

**载荷一律裸字节**（无帧头），完整性靠"长度 + 累加和"两条互补机制，和 `BURST_W` 一致。
`BURST_R` 是可整体重发的幂等操作，校验不过就整条重发。

#### 异步事件上报（P3 新增，是唯一打破"一问一答"的东西）

断点命中是**目标主动发起**的事件，而响应帧里**不回显 op**，主机原本靠严格锁步配对。
解法不需要给帧加序号：**响应帧的 `status` 高位置 1 表示"这是事件不是响应"**。

```
异步帧: status = 0x80 ，data = STAT 的同一个状态字打包
```

- 主机规则：**任何 `status ≥ 0x80` 的帧都是事件，无论它当时在等什么。**
  现有状态码全在 `0x00–0x09`，两个集合不重叠，所以不需要 `SEQ` 就能消歧。
- DM 规则：命令在途（收到第一个请求字节 → 响应发完）期间**不发**异步帧；
  事件先粘在状态寄存器里，DM 回到空闲再发。既避免响应/事件交织，又不会丢事件
  —— 信息同时也在 `STAT` 里，**轮询永远拿得到**。
- 于是主机可以二选一：**轮询**（`STAT` 不碰总线，跑着也能答，每 50ms 一次）或
  **阻塞等异步帧**（`CONT` 后直接读，命中时近零延迟，且省掉轮询流量）。
  两条都要实现：轮询是不大会挂的保底，异步是体验。

**实现时补了一道闸：异步帧只在链路连续空闲 ≥ 约 1.6 个字节时间时才发。**
理由是半双工的一个硬约束 —— 发响应期间到达的字节是要丢的（停等流控）。如果事件帧
和主机刚发出的命令帧撞上，命令帧的前几个字节会被丢掉。命令都幂等、重传能自愈，
但"运行到断点"这类不幂等的命令就难受了。加了空闲闸之后：主机正在发命令时一定不空闲，
事件自动让路；主机在提示符下等断点时链路本来就是长时间空闲的，事件照样即时。
（这条是实现时才想到的，属于"设计时没想到、测出来才补"的那一类。）

**为什么现在仍然不需要 CRC16 + ARQ**：新增的命令里，`REG_READ`/`STAT`/`BURST_R`
都是只读或幂等（§2.1 的三条机制照样管用）；`REG_WRITE` 同址同值是幂等的；
`BP_*` 是幂等的。**只有"运行到断点"这类命令不是** —— 它的状态依赖执行历史。
所以它不靠重传来保证，而是靠**运行看门狗 + `ABORT`**（§3.5）。真到了要做
"读清标志 / FIFO 出队 / 自增续传"这类非幂等操作时，才必须上 `SEQ`。

> **实现时改掉了一个设计**：原方案是"运行期间收到的**任何字节**都中止本次运行"。
> 那样很便宜，但**主机的 `HALT` 命令会失步** —— 帧的第 1 个字节触发打断，
> 第 2 个字节在 DM 回到 `P_WAIT` 之后被当成新的帧首。所以改成显式的 `OP_ABORT`：
> 收帧的闸门**不看运行状态**，运行期间照常收命令（`STAT` 也就能随时答）。
> Ctrl-C 由主机侧翻译成一条 `ABORT` 帧（约 0.9ms，人感觉不到）。

---

## 3. 关键技术决策

### 3.1 停机：掐 CPU 的时钟（已实现；不是拉复位，也不是逻辑冻结）

三个候选先摆在一起，因为"停机"这个动作决定了后面所有东西：

| | 拉复位 | 逻辑冻结（本文档原来的方案） | **掐时钟（现方案）** |
|---|---|---|---|
| CPU 状态（PC/寄存器/mpc） | 全清 | 保留 | 保留 |
| `div32`/`mul32` | 清 | **拦不住**：`start` 是 `operate` 的组合函数，会自己跑完并置 `done` | 跟 CPU 一起停住 |
| 要改的 RTL | 0 | `mcode_ctrl` + `mctrl_bitmap` + `pcptr` + `regf` 逐个加 `stall` | **一行**：给 `cpu` 换一个门控时钟 |
| 时钟域 | 单 | 单 | 只有 `cpu` 在门控域，DM/RAM 在自由域 |
| 停机点 | — | 得挑安全点（微指令边界） | 任意半周期，状态自洽 |

**先否掉拉复位**：复位会把 PC / 通用寄存器 / `mpc` 全清掉，只能"下载完从头跑"。
而这里真正要的是**运行时**改数据或改程序再**原地继续**，所以必须保留状态。

**为什么不用原来的"逻辑冻结"**：CPU 内部正负沿混用（`mcode_ctrl_v2` 的 `mpc` 在 `negedge`、
`pcptr` 用 `posedge ~clk`、`regf` 用 `~clk`、`div32`/`mul32` 两个沿都占），
逻辑冻结要在每个模块里把写使能、`mpc`、`entry`、`ctrl_signal`、`pc_pointing` 逐个门住，
**漏一个就是"半冻结"**，而且 `div32`/`mul32` 的 `start` 是 `operate` 的组合函数，逻辑上拦不住。
相比之下，掐时钟是"一个门控对全部时序逻辑同时生效"，而那两处正是逻辑冻结的软肋。

**掐时钟为什么不会把状态掐坏**：门控停在"某个上升沿之后"，恢复时第一个沿正好是配对的下降沿，
正负沿的交替顺序不变 —— 状态既不丢，也不会被重复应用。这不是巧合，是时钟门控的固有性质；
也正因为如此，"每个模块都加一遍 stall"才能换成"一行门控"。

已实现的形态（`rtl-design/soc_v2.v`，`dbg.v` 产出 `debug_stop`）：

```verilog
// 只喂 cpu：DM / 北桥 / hsb_ram / virt_sram 必须留在自由时钟上，
// 否则时钟一停 DM 自己也动不了、RAM 也写不进去。
wire cpu_clk = clk | dbg_stop;
cpu cu(.clk(cpu_clk), .rst(rst | dbg_cpu_rst), ...);
```

必须守住三条（每条都对应一个会真出问题的坑）：

1. **门控只加在 `cpu` 上。** 这是本方案唯一的新时钟域边界，且只在停机期间存在：
   门控打开时 `cpu_clk` 与自由时钟同沿，所以 CPU↔从机 的握手在正常运行下没有 CDC 问题；
   停机期间 CPU 既不驱动 `valid` 也不采样 `done`，更没有。
2. **`debug_stop` 必须是自由时钟域里上升沿打出来的寄存器。** DM 按 `clk` 上升沿更新它，
   于是它变化时 `clk` 已经是 1，`clk | debug_stop` 不产生毛刺、也不会让 CPU 多挨一个"早沿"
   （否则 CPU 会在相位不对的时刻采到从机正在变化的 `ready/done`）。另外，DM 自己也必须吃**自由**时钟，
   否则它没法把自己停掉的时钟再放开 —— 这是"用 MCU 供时钟"那条路（`debug-system-mcu-bridge.md` §6.1）
   的同一个雷。
3. **释放顺序：先把总线事务跑完（等 `req_ready` 回 1）再撤 `debug_stop`。**
   DM 只在 `P_EXEC` 里动这个位，那时它不在事务中，所以这条自动成立。

残余风险（写下来，别忘）：CPU 冻结时若正卡在 `req_valid=1` 等 `done`，恢复后那一笔会被**重放**
（CPU 的地址/写数据都是冻结值）。对内存是幂等的，无副作用；但若恰好停在"写中断控制器"这类
**非幂等寄存器**的瞬间，那一笔也会被重放一次。要彻底避免就得让 DM 先等 CPU 走到微指令边界
（也就是下面 §3.5 的 `STEP_MICRO` 语义）；本轮不做。

> 保留一句：如果将来真要"精确停在微指令边界"或者要统计周期数，逻辑冻结那套还是绕不开的。
> 掐时钟解决的是"停机/继续"这一类需求，它不提供停机点的选择权。
>
> 下文（§3.2~§3.7、§4、§7）里写的 `dbg_stall` 一律读作本节的 `debug_stop`，
> "放开 stall"就是"放开时钟"。

### 3.1b 停机机制的下一步：门控时钟 → 时钟使能（P3，**已实现**）

> **已实现**：`rtl-design/` 下 8 个文件加了 `ce`，`soc_v2.v` 里那句
> `cpu_clk = clk | dbg_stop` 与 `-D BUFG_CLK` / `BUFG` 整条撤掉，
> `cpu` 现在接 `clk` + `ce`（`ce = (rm != RM_STOP) | dbg_rf_we | dbg_pc_we | cpu_rst`）。
> 验收判据"IPC 表逐位不变"**已实测通过**（`test-instr/autotest/run.sh` 的输出与
> 改前逐字节相同）。

§3.1 讲的掐时钟是**P3 之前板上跑着的那一版**（`-D DBG` + `-D BUFG_CLK`），它把
"停机 / 原地继续"解决得很干净。但 P3 要加的**断点 / 单步 / 写寄存器 / 改 PC**
让它露出三个硬伤：

1. **门控域成了一个新时钟边界**：断点比较器要跨它（`mc_mpc`、`past_pc` 在 `cpu_clk` 域，
   而 `debug_stop` 必须待在自由域，否则它没法把自己停掉的时钟再放开）；
2. **门控结果必须推全局时钟网**，否则就是 §7.3 那次 hold 违约；
3. **致命的一条**：`cpu_clk` 钳在 1 时 `~cpu_clk` 钳在 0，**没有任何边沿** ——
   而 `regf` 和 `pcptr` 的写口都在 `posedge ~clk` 上。于是"写一个寄存器"这种
   最基本的调试动作**根本做不到**（造一个边沿就会顺带把 `mpc`/`pc`/`iret_addr` 一起推走）。

改成一个**时钟使能** `ce`（CPU 仍吃自由时钟 `clk`，`ce=0` 即冻结），三个问题一起消失：

```verilog
cpu cu(.clk(clk), .ce(cpu_ce), ...);   // 不再有 cpu_clk 这个新时钟域
```

- **同域**：DM 与 CPU 同一个 `clk`，比较器、状态采样、PC 统计采样都不是跨域；
- **不再需要 BUFG**：没有门控时钟，`-D BUFG_CLK` 与那个 `BUFG` 例化都可以撤掉
  （**注意**：撤掉之前要先确认 `-D DBG` 下确实没有别的门控时钟，且 §7.3 的教训不复发）；
- **每个状态元件各有一个 enable**，于是"只叫醒要动的那个"成为可能 —— 见下。

**逐拍等价**：`ce` 是在 `clk` 上升沿打的寄存器。在某个上升沿把它撤成 0 时，
**那个上升沿照样发生**（读到的是沿前的旧值 1），紧跟的下降沿被冻住 ——
这与门控时钟"钳在 1"的行为**完全一样**。所以换 `ce` 是纯等价变换，
**验收判据就是 §6 的 IPC 表逐位不变**，不需要逐条比对波形。

**正负沿都要盖住。** CPU 两个沿都在用：`regf`（经 `~clk`）、`pcptr`（`posedge ~clk`）、
`instr_reg`、`mcode_ctrl_v2` 的 `mpc`、`div32`/`mul32` 各有一块在 `negedge`；
`alu_res`、`data_temp`、`isr_running`、`ctrl_signal`、`opcode` 在 `posedge`
（`iret_addr` 2026-10-05 搬到 `intr_ctrl.v` 了，不在 CPU 里 —— 见 §3.4 的 `18` 行）。
一个 `ce` 对两个沿同时成立（它在一个周期内稳定），所以不用拆成两个 enable。

**这同时就是"写寄存器 / 改 PC"的解法**：给目标元件一个**单独**的 enable。

```verilog
ce     = 主体 enable（0 = 冻结）—— 盖住两个沿上的所有其它时序逻辑
ce_rf  = ce | dbg_rf_we      // 只让 regf 的那个 negedge 更新
ce_pc  = ce | dbg_pc_we      // 只让 pcptr 的那个 negedge 更新 —— 这就是 SET_PC
```

`regf`/`pcptr`/`mpc` 都在**同一个** `negedge` 上更新，所以必须把 `ce_mcode` 压住，
否则写一个寄存器会顺带把微地址推进一格。有了逐元件 enable，这件事变成"选谁醒"，
而不是"造一个受控单拍再把其余东西全冻住"——`dbg_freeze` 那种往 `mcode_ctrl` +
`pcptr` + `cpu` 里逐个插条件信号的改法就不需要了。

⚠ 代价是**要逐个文件加 enable**：`cpu_2bus_ver.v` / `mcode_ctrl_v2.v` / `pcptr.v` /
`regf.v` / `instr_reg.v` / `alu.v` / `mul32.v` / `div32.v`。这是本路线唯一的代价。
好在它**纯加性、且 `ce=1` 时行为逐拍不变**，所以整条回归链
（`test-instr/autotest/run_*.sh`、IPC 表、`make dbg-sim`）本身就是验收网。
风险最高的两处是 `mul32`/`div32` —— 它们的 `start` 是 `operate` 的组合函数，
逻辑冻结本来拦不住，**必须冻内部状态**；这既是选本路线的主要理由，
也是最该重点仿真的地方。

### 3.2 DM 作为第二总线主机

CPU 只有一个主机口（`cpu.req_*`），`north_bridge` 是从机。让 DM 也能访问内存，最省事的位置是 **`soc_v2.v` 里 `north_bridge` 之前加一层 mux**：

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

因为互斥由 `dbg_stall`（= 实现里的 `debug_stop`）保证，**不需要仲裁器**，也就没有死锁风险。
将来若要"不停机偷看内存"，再升级为带优先级的仲裁。

> **已实现**（`rtl-design/soc_v2.v`，`` `ifdef DBG `` 块）：就是上面这段，`dbg_owns_bus` 取 `debug_stop`。
> 三处与上图不同，都是实现时才发现该这么写：
> - 应答侧**不用额外三行 assign**：`nb_req_ready/done/rdata` 是北桥的输出、CPU 和 DM 都直接接上去即可
>   （CPU 被钳住时它不采样，DM 事务期间 CPU 的 `req_valid` 已经被 mux 切掉了）。
> - `dbg_owns_bus` **不需要对 `debug_stop` 做延迟**。看起来该延迟一拍、免得在切换那一拍让 CPU 采到
>   DM 的地址译码结果，实际上不用：`debug_stop` 是 `clk` 上升沿打出来的，它变化时那个上升沿已经
>   被 CPU 吃掉了（那一刻 mux 还指着 CPU），此后 CPU 再也拿不到沿。释放方向同理 ——
>   mux 是在 `debug_stop` 落下的瞬间就切回 CPU，而 CPU 恢复后的第一个沿是**下降沿**，更晚。
> - `dbg_rx`/`dbg_tx` 是 `soc_v2` 新增的两个端口；不定义 `DBG` 时整块裁掉、
>   `dbg_tx` 恒 1、`dbg_rx` 不用，所以现有 8 个 tb 和 `pico_top` 一行都不改。

DM 侧做一笔总线事务（以写为例）：

```
req_valid=1, req_we=1, addr, wdata, byte_en=4'hF
  → 等 req_ready
  → 等 req_done
  → req_valid=0
  → 等 req_ready 回到 1
```

注意 CPU 读回数据时在 `cpu_2bus_ver.v` 里按 `req_byte_en` 做了字节通道屏蔽（`req_rdata[15:8] = req_byte_en[1] ? ... : 0`）。**DM 读子字时必须自己做同样的屏蔽**，否则 `lbu`/`lb` 的语义会不对。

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

### 3.4 状态导出：侧带端口 + 停机保证一致性

**状态口是纯侧带的，不映射进内存图。** 也就是 `REG_READ idx` 走一条从 DM 直连
`cpu` 的专线，而不是"把寄存器映射到 `0xF000_0000` 之类再 `LB`"。理由：不动内存图、
不可能被误译码（§2.3 的"松译码"），而且**不需要总线事务**，读一个寄存器是零拍的。

```
cpu 新增:  input [7:0] dbg_idx ;  output [31:0] dbg_val
```

取法清单（`REG_READ` 的 `idx` 就是这张表；`REG_DUMP base,cnt` 一次流式读回连续一段，
`info registers` / GDB 的 `g` 走它，省掉 32 个来回）：

| idx | 名称 | 来源 | 备注 |
|-----|------|------|------|
| `00–0F` | `R0–R15` | `regf` 的 `regA/regV` 调试读口 | 只需把 `regA(4'b0)` 改接 DM；r0 恒 0 由 `RD_ASSIGN` 保证 |
| `10` | `PC` | `pc_pointing` | "下一条要取指的地址" |
| `11` | **`CUR_PC`** | `past_pc` | **"当前这条指令的地址"**，调试器真正要的是它 |
| `12` | `MPC` | `mc_mpc` | 微地址 |
| `13` | `OPCODE` | `mc_opcode` | |
| `14` | `CTRL` | `mc_ctrl_signal` | 当前微指令控制字，配合 `mctrl_signal_bitmap_v2.vh` 可解出"这一拍在干嘛" |
| `15` | `IR` | `ir_instruct_out` | 当前指令字 |
| `16` | `FLAGS` | `{LQF,GQF,LTF,GTF,RZF,PQF}` | |
| `17` | `CPUSTAT` | `{is_ifetch, isr_running, interrupt_pending}` | |
| `18` | `IRET_ADDR` | `cpu.iret_addr_in`（**真身在 `intr_ctrl` 的 MMIO `0x3E0`**，2026-10-05 搬过去；这里只是透读同一个寄存器） | |
| `19/1A` | `DTMP0/1` | `data_temp[0/1]` | |
| `1B` | `ALU_RES` | `alu_res` | |
| `1C/1D/1E` | `BUS_ADDR/WDATA/CTL` | `req_addr` / `req_wdata` / `{valid,we,byte_en,done,ready}` | 抓"卡在哪笔总线事务上" |
| `1F` | `ISR_ENTRY` | `isr_entry` | |
| `20–2F` | **`CSR0–CSR15`** | `cpu` 的 CSR 文件（调试侧译码 `csr_rdata_dbg`，由 `dbg_idx[3:0]` 选号；指令侧另走 `csr_sel = data_temp[0]`）| 2026-10-10 加。目前只有 `CSR0 = CTX`（寄存器组号，5 位）。**可读也可写**（`REG_WRITE`），和 10–1F 那一窗只读不同 —— CSR 本来就是软件能写的东西，调试器只是换了个发起者 |
| `30+` | — | — | 未实现 → `BAD_ADDR`（**精确译码，不别名**）|

CSR 那一窗的读/写是**侧带**（`dbg_csr_re`/`dbg_csr_we`/`dbg_csr_wd`），不走总线、
不进内存图。

> ⚠ `dbg_csr_we` **不进 cpu 的 `ce`** —— 停机期间写一个 CSR 只动那一个寄存器，
> `mpc` / `alu_res` / `data_temp` 一概不动。这跟通用寄存器那条路（`dbg_rf_we`
> 会把 `cpu_ce` 拉高一拍、再靠 `rf_ce` 单独放行）是刻意不同的做法：CSR 不需要
> 叫醒 regf，也就没有理由去动整条时钟使能。

因为停机是"冻结"而不是"断电"，这些值在停机期间是静止的，**逐个慢慢读不会互相不一致**，
不需要为了原子性造快照寄存器组，`SNAPSHOT` 这条命令因此被砍掉。
（运行中读单个 `CUR_PC` 也是"原子"的 —— 它是一个寄存器。这白送了一个
**统计式 PC 采样器**：`REG_READ 0x11` 在跑着的时候反复发，115200 下约 700 次/秒，
对慢循环足以画出热点。代价是跨域采样偶发错值，做 profile 无所谓、做正事不行。）

#### 读口：保留专用 `regA/regV`，不去复用 `rs1/rs2`

曾经考虑过"停机时把 `ra1`/`ra2` 从 `id_rs1`/`id_rs2` 切到调试索引、读 `rd1`/`rd2`，
省掉专用端口"。**实测否掉了**，理由不是想当然，是拿真实 `regf.v` / `cpu` 跑的
`yosys 0.59 + synth_gowin` 对照：

| 变体 | `RAM16SDP4` | DFF | 结论 |
|------|------------|-----|------|
| 现状（`regA(4'b0)`） | 16 | 284 | 寄存器堆的 480 位**全在分布式 RAM 里**（否则 DFF 应是 284+480） |
| 启用 `regA/regV`（第 3 个读口） | **24** | **284** | **DFF 一个没多**，仍是分布式 RAM |
| 把 `ra1` 用 mux 切给调试器 | 16 | 280 | DFF 也没多，但**非 RAM 门级单元从 50348 涨到 60909** |

- 单看 `regf` 一个模块，规律是线性的：**每个读口 = 8 个 `RAM16SDP4`**
  （1 口 8 个 / 2 口 16 个 / 3 口 24 个）。整板 `pico_dbg_top` 里正好也是 16 个
  —— 那 16 个就是寄存器堆的两个读口，没有别的用户。
- 所以"启用 `regA/regV` 会让寄存器堆变成大量 FF"**不成立**；代价只是 **+8 个
  分布式 RAM 单元 ≈ 32 个 LUT4**。
- 反过来，复用 `rs1` 读口贵得多：多约 **6500 个门级单元**。原因是读地址一旦是 mux 输出，
  工具就没法再用 RAM 自己的地址口做选择，只能在外面搭 16:1 的 mux 树
  （`MUX2_LUT5`/`MUX2_LUT6` 数量暴涨）。
- 更要紧的是**位置**：那个 mux 正好加在 `id_rs1 → rf.ra1 → rd1 → 总线 mux → abus → ALU`
  这条活跃关键路径上，而板子**已经超时序预算**（nextpnr: fmax 21.43MHz vs 27MHz 时钟）。
  `regA/regV` 是只有调试器用的死端口，加几级都不影响任何真实路径。

> 诚实限定：CPU 这一层的**绝对 LUT 增量**有噪声（abc9 在新增输出后会全局重优化，
> 见过同类变体总数反而下降），所以只信两条：**RAM/DFF 计数**，以及**单独 `regf` 的对照**。
> 结论（专用口更便宜、且不在关键路径）在两条干净证据上都成立。

#### 写口：复用 `wa/we/wd`，用逐元件 `ce` 精确落笔

`regf` 只有 1 个写口，再加一个写口才是真会逼出复制或 FF，所以**写侧复用现有写口**：

```verilog
regf rf(
  .clk  (~clk),
  .ra1  (id_rs1), .ra2(id_rs2),              // 读通路零扰动
  .regA (dbg_idx[3:0]), .regV(dbg_val_low),  // 专用调试读口
  .wa   (dbg_sel ? dbg_idx[3:0] : id_rdr),   // 复用写口
  .we   (dbg_sel ? dbg_we       : rf_we),
  .wd   (dbg_sel ? dbg_wd       : alu_res_comb)
);
```

`dbg_sel` 就是"停机时切、跑起来自动恢复"的开关；跑着的时候三个 mux 全指向原通路，
与现在**逐位相同**。

关键在**怎么让它真的落笔**：§3.1b 的 `ce_rf = ce | dbg_rf_we`。`regf` 的写在
`negedge`，而 `mpc` 也在同一个 `negedge`，所以必须同时压住 `ce_mcode`，
否则写一个寄存器会顺带推进微地址。有了逐元件 enable，这是"选谁醒"，一次 negedge 精确完成，
**不需要复位微码时序**。

`SET_PC` 同理：`ce_pc = ce | dbg_pc_we` 让 `pcptr` 单独更新一次。
`pcptr.v` 里那段被注释掉的 `fw_en` 正是干这个的，恢复成仅调试使用的 `fw_en/fw_val`。
这与现有仿真调试器 `jmp` 命令"force PC + 清 `mc.step`/`opcode`"是同一套语义，
只是从 `force` 变成了 RTL 端口。

### 3.5 单步语义与停机点：钉在 `mpc == 1`

`tbs/debugger-v2/tb.v` 里"吐一个时钟"的做法在硬件上要重新定义，因为硬件有总线等待。

#### 先确定唯一的"安全停机点"：取指公操作的最后一行

微码的取指公操作是 **2 行**（`mcode_srcs/00-0-ifetch-public-operate-nop`，占 `mpc 0..1`，
2026-11 取指预取之后取指令不再由微码发总线事务）：
`mpc == 0` 等指令缓冲 + 写 IR，`mpc == 1` 是 `mctl_nrst & end_instruct`（pc += 4）。
而所有指令的入口地址（`rtl-design/data/oem.hex` 里非零值最小是 `0x2`）都 ≥ 2，
所以 **`mpc == 1` 是每取一条指令恰好一次、且绝不出现在指令体里的边界**。

⚠ 与旧版的差别（取指预取之前 IF 是 4~5 行、停机点钉在 `mpc == 3/4`）：
**那一拍 CPU 仍然不驱动 `req_valid`，但总线上可能正有一笔"取指预取"事务在飞**。
这不会坏事：DM 拉停时 `h0` 的 mux 切到 DM，CPU 侧的 valid 直接撤掉，适配器按
"等主机撤 valid"正常收尾；DM 自己的总线状态机本来就要求"先看到 `req_ready` 再抬 valid"。
CPU 的预取 FSM 在 `ce=0` 期间被打回空闲，恢复时 flush，见 `rtl-design/instr_prefetch.v`。

```
negedge T      : mpc <= 1                 （mcode[0] 的 pref_valid 满足）
[T, T+0.5)     : mpc == 1，CPU 的 req_valid == 0
posedge T+0.5  : ctrl_signal <= mcode[1]；get_instr_opcode <= 1；opcode <= din
                 ★ DM 在这一拍**组合**采到 mpc == 1 → 抬起停机
negedge T+1    : ★ 被吃掉 ★（本该 pc += 4 且 mpc <= entry）
```

停机状态：`PC == addr(N)`（**还没 +4**）、`CUR_PC == addr(N)`、`mpc == 1`、
`opcode == N 的 opcode`、IR 里是本条指令。

**PC 正好指向"即将执行的那条指令"，且停在指令边界上** —— 两个性质一次到位，
而且是零延迟得到的（DM 在同一个 posedge 做决定，只需半个时钟周期的余量，
27MHz 下 18.5ns，比较器 + 寄存器 + 或门总共几 ns）。

⚠ **实现上的坑，先写下来**：比较器必须直接用**组合**的 `mc_mpc == 1`，
**不能用 `get_instr_opcode`**。后者是寄存器，在上述 `posedge T+0.5` 才置 1，
而 DM 恰好在同一拍采样，只能看到旧值 0 —— 用它就会晚半拍，等 `negedge T+1` 过去才停，
那时 PC 已经 +4、`mpc` 已经跳到 `entry`，停机状态就变成"PC 指向下一条、却停在指令中间"，
**显示出来的 PC 全是错的**。

#### 停机点的"干净"，是同步停机与异步停机的分界

| 动作 | 停机点 | 总线 |
|------|--------|------|
| `HALT`（异步，现状） | 任意半周期，状态自洽 | **可能停在总线忙的微步上** |
| `HALT flags[0]=1`（同步） | 跑到下一个 `mpc == 1` 再停 | 保证空闲 |
| 断点 / `STEP_INST` | `mpc == 1`（天然同步） | 保证空闲 |

异步 `HALT` 仍有价值 —— 想抓"卡在等总线"的现场时，恰恰要停在忙的时候 ——
但**日常应该用同步的**，它的停机状态可复现、可比较。

#### 三种粒度

| 命令 | 语义 | DM 实现 |
|------|------|---------|
| `STEP_CYCLE n` | 放开 `ce` 走 n 个时钟 | 计数器 |
| `STEP_MICRO n` | 每条微指令走完（`mpc` 前进 n 格，含等待总线/ALU 的周期） | 锁存 `mpc`，放开直到 `mpc != latched` |
| `STEP_INST n` | 每条指令走完（第 n 次 `mpc == 1`） | 放开直到 `mpc == 1` |

- **`STEP_INST` 的判据不是文档早先设想的 `inst_done`。** 原方案用
  "`!mctl_nrst && mpc != 0`"（每条指令最后一个微码字都把 `mctl_nrst` 拉低）表示"一条指令结束"。
  它能用，但停点落在指令末尾，而**断点和 `RUN_UNTIL` 只能落在 `mpc == 1`**；
  两处不一致的话，`CONT` 到断点、`STEP_INST`、step over 会得到三种不同的机器状态。
  统一到 `mpc == 1` 之后三者收敛到同一个状态，而且这个状态的总线空闲是微码**明确约定**的
  （`00-0-ifetch-public-operate-nop` 里那句"约定取指令结束时内存状态必须是 ready"），
  指令末尾则没有这个保证（`lw`/`sw` 的最后一个微码字可能正是一笔总线事务）。
  `tbs`/IPC 表用的 `soc.cu.mc.get_instr_opcode` 是同一个事件的寄存器版，语义对得上。
- 从任意**异步** `HALT` 点第一次 `STEP_INST` 会跑到下一个边界（可能是半条指令），
  之后每次正好一条。
- `STEP_MICRO` 的"锁存 `mpc`、跑到变化"定义天然避开"停在半笔总线事务上"：
  `mpc` 变化说明上一微指令的等待条件已满足。
- `RUN_UNTIL addr` = 临时断点（`BP_*` 的一个槽 + `temp` 标志，命中后自动清除），
  用于实现 step over。

#### 运行必须有出路：看门狗 + 打断

`RESUME` / `RUN_UNTIL` / `STEP` 都是"放开直到某条件成立"，**条件可能永不成立**。
两道保险，缺一不可：

1. **运行看门狗**：`RUN_TMO` 寄存器给出拍数上限，超了自动停机并回 `RUN_TMO`
   （不然主机崩了板子就一直跑）。
2. **打断**：运行期间**收到的任何字节都中止本次运行**，回 `ABORT`。
   这就是 Ctrl-C，很便宜：把"运行中"也加进 DM 收字节的状态集即可。
   注意它和 §2.3 的异步事件规则配合 —— 运行中大概念上 DM 不说话，所以不会有
   响应/事件交织。

**为什么运行类命令不需要重传机制**：它的结果依赖执行历史，不是幂等的
（重发 `RUN_UNTIL` 会从新位置继续跑）。所以它的可靠性靠"看门狗 + 打断 + 事后用
`STAT` 读停机原因"，而不是靠重发。见 §2.3 末尾。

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

### 3.7 断点、停机原因与状态字

#### 状态字（`STAT` 的响应 `data`，异步帧的 `data`，同一套打包）

```
[31:16] stop_code    断点槽号 / 步进粒度
[15:8]  stop_reason  0=NONE(跑着) 1=HOST_HALT 2=BP_PC 3=WP_WRITE 4=WP_READ
                     5=STEP_DONE 6=RESET_DONE 7=RUN_TMO 8=ABORT
[7]     dbg_stop     [6] dbg_cpu_rst   [5] 停点是否在指令边界   [4] 看门狗使能
[3:0]   bp_hit_mask  哪些槽命中
```

`[5]` 那一位置出来，是因为**异步 `HALT` 的停点不保证干净**（§3.5）——
主机应该知道"我现在看到的现场是不是一个可复现的边界状态"。

#### 硬件断点：4 个槽，可配 PC / 数据写 / 数据读

```verilog
bp_hit[i] = bp_en[i] && (bp_type[i] == PC) && (mc_mpc == 1) && (past_pc == bp_addr[i])
          || bp_en[i] && (bp_type[i] != PC) && cpu_req_valid
             && (bp_type[i] == WRITE ? cpu_req_we : !cpu_req_we)
             && (cpu_req_addr == bp_addr[i]);
```

- **PC 断点用 `past_pc` 而不是 `pc_pointing`**：`past_pc` 就是"当前这条指令的地址"
  （在 `mc_mpc == 0` 锁存），`pc_pointing` 在 `mpc == 1` 时已经 +4。用 `past_pc`
  才能表达"停在地址 X 这条指令执行之前"。
- **天然不会立刻重复命中**：命中后主机 `RESUME`，`past_pc` 仍是 `bp_addr`，
  但比较只在**下一个** `mc_mpc == 1` 发生，那时 `past_pc` 已经是下一条指令了。
  自环（`j self`）例外，兜底做法是"暂停该槽 → `STEP_INST` 一次 → 恢复该槽 → 继续"，
  四步全是已有原语。`RESUME` 之后主机也可以直接走这条路径，行为最一致。
- **数据 watchpoint 只能"命中后停"**：存已经在本拍写进 RAM 了。
  所以命中时把 `past_pc` / `req_addr` / `req_wdata` 锁进 `HP_HIT_*` 寄存器，
  主机就能报告"是 PC=Y 那条指令写了地址 X，值 Z"。需要把 `cpu_req_*` 几根已经
  在 `soc_v2.v` 里的 wire 接进 DM。
- **4 个槽 ≈ 400~500 LUT**（每槽 32 位地址寄存器 + 32 位比较 + 控制），
  相对 18K 是小头；`4` 是"一个常驻 PC 断点 + 一个 `RUN_UNTIL` + 余量"的最小够用数。
- 微码断点（§3.6）复用同一套比较器框架，只是把匹配条件换成 `(mc_opcode, mpc)`。

### 3.8 调试控制台（P3.5）：程序 -> 主机的字符输出

**要解决的问题**：程序（含 bootloader / MAIN.EXE）想打日志，而现在只能走用户
UART（`uart1`，pin 73/74）—— 那需要**另外插一根 USB-TTL**。调试口（pin 69/70，
板载 BL616 USB 串口）本来就连着主机，让程序直接往它打字符是最省事的形态。

**接口（软件侧就一条 CSR）**

| 操作 | 含义 |
|---|---|
| `csrr rd, r0, 15` | `rd[0] = ready`：1 = 上一个字符已被主机取走，可以写下一个 |
| `csrrw r0, rs, r0, 15` | 把 `R[rs][7:0]` 作为一个字符送出去 |

CSR 15 在 CPU 内部**仍然是"未实现的号"**：读回只有 bit0（来自 DM 的
`con_ready`），写不动任何架构状态。CPU 只是把指令侧 CSR 写的三根线
（`csr_we` / `csr_sel` / `csr_d`）随侧带引出，**号是不是 15 由 DM 判** ——
"什么号算控制台"只有一份真相，不在 CPU 里再抄一遍。

程序侧就是 [devices/dbg-con/dbg_con.h](../devices/dbg-con/dbg_con.h)（`dbg_puts` /
`dbg_hex` / `dbg_dec` …）+ [dbg_con.s](../devices/dbg-con/dbg_con.s)（一个 9 条指令
的 `dbg_putc`，cproc 没有内联汇编所以必须是汇编）。`boot/mkboot.sh` 与
`boot/mkexe.sh` 自动把它链进每个程序（几十字节）。

**为什么是"一个字节 + pending"，没有 FIFO**

程序打印是**停等**的：`dbg_putc` 轮询 ready，为 1 才写下一个字符；DM 收到
`0x04 CON` 才把字符交出去。没有 FIFO 就没有队列管理、没有 1 块 BSRAM、
也不碰北桥（不用加第 14 个设备口）。代价是打印期间目标被拖慢（每字符一次
主机往返，~250–500 字符/秒），这对**调试输出**是可接受的 —— 就像 gdb 的日志。

**三道流控，缺一个就会挂死/卡死目标**

1. **软件轮询**：`dbg_putc` 先读 ready 再写（和 `uart_putc` 一个形状）。
2. **DM 的 `con_watching`**：最近 `CON_IDLE_MAX`（~150ms @27MHz）内没收到
   `0x04 CON` ⇒ `con_ready` 恒 1。于是**没人看的程序全速跑**，字符直接丢并
   计入丢弃计数 —— 上电自跑、主机没 attach 时不会卡在打印上。
3. **`dbg_putc` 的有界等待**：主机中途掉线时最多等几十 ms 就丢掉这个字符。
   绝不把目标挂死。

**`CON` 是协议里唯一一条非幂等命令**（读清 / 出队那一类）：响应回出去的同一拍
pending 被清。所以主机**不重传**它（`Dbg.con_read` 单独实现，失败只丢一个字符）
—— 这与其它命令"失败整笔重发"的规矩刻意不同。真要做到不丢，就得上 SEQ/ACK
或 FIFO，那是另一个量级的复杂度，对调试输出不值。

**没有 FIFO 带来的两个直接事实**

- **attach 之前的日志拿不回来**：上电自跑那段输出在没人轮询时已经丢了。
  想看就 attach 之后 `reset`（从 PC=0 重跑）再 `con`。
- **它不能替代用户 UART**：没有输入方向、正式数据通道仍然是 `uart1`。

**主机侧怎么显示（`tops/dbg/myrisc32-none-abi-dbg.py`）**

- **默认开**：停在 `(dbg)` 提示符时就持续显示程序打的字符，不用先敲 `con`
  再盯着。实现是一个后台线程，只在自己轮询 `0x04 CON` 时持有串口锁 ——
  和命令帧互斥，`BURST_W` 那种"请求 + 载荷一口气写"不会被插帧。
- `con off` 关掉（目标立刻回到"没人看"的全速状态）、`con on` 打开、
  `con status` 查询；`con` **单独敲**仍是原来的阻塞式查看（Ctrl-C 只退出
  本模式、不停目标），`c wait` 期间也照旧自动刷。
- 输出按**行**攒：见到行尾 `\r` / `\n` 立即打（成对的 CRLF / LFCR 算一个，
  否则程序发 `"\n\r"` 时会在主机上多出一个空行）；程序长时间不换行时，
  残行攒到 100ms 静默或 79 字节就冲出去，避免把提示符行刷成碎条。

**为什么不是另外两条路**

- **异步事件帧**：RTL 骨架已有（`status ≥ 0x80`），但主机的传输层是严格
  "一问一答"（每笔命令前 `reset_input_buffer`、只读 6 字节），要支持目标主动
  说话就得把 `Dbg` 重写成"读帧线程 + 响应/事件分流"，而且半双工停等协议下
  事件帧和命令帧会撞（DM 发帧期间收到的字节直接丢）。
- **专用 MMIO 控制台设备**：北桥要加第 14 个设备口（`N_DEV` 及一串硬编码位置 +
  `owner_tb`），还占 1 块 BSRAM，只为一个调试输出不值。

**实现状态**：仿真已验（`make dbg-sim` 的 [103]–[109]：下载控制台测试程序 → RESET → 逐字符取回
`"Hi\n"`、不守 ready 连写只留最后一个且丢弃计数 +2、没有重复上报、
CSR 15 读侧 ready=1、收尾干净）。
**待上板**。

---

## 4. RTL 改动清单（加性，逐文件）

**已完成**（这一列的行就是本次落地的全部改动）：

| 文件 | 改动 | 状态 |
|------|------|------|
| **新增** `tops/dbg/dbg.v` | DM 本体：UART 帧链路（复用 `devices/std-uart` 两个标准实现）、命令状态机、握手总线主机 FSM、字节间超时、`HALT/RESUME/RESET`、`BURST_W` | ✅ 已实现（约 540 行，含大段注释） |
| `rtl-design/soc_v2.v` | `` `ifdef DBG `` 块：例化 `dbg`（实例名 `dm`）、主机口 mux、`wire cpu_clk = clk \| debug_stop`、`rst \| dbg_cpu_rst`；新增 `dbg_rx`/`dbg_tx` 端口与 `dbg_reload` 参数 | ✅ 已实现 |
| **新增** `tbs/dbg-tb.v` | 引脚级 UART 主机模型 + 39 项端到端检查（`make dbg-sim`） | ✅ 已实现 |
| `virt_sram.v` / `handshake_bus_ram_64K.v` | **不用改**（DM 走总线访问） | ✅ 果然没改 |
| `north_bridge_v2.v` | 也不用改：DM 是挂在**它的主机侧**，从机侧（含片选）不受影响 | ✅ 果然没改 |
| `Makefile` | 新增 `dbg-sim` 与 `dbg_srcs`（= `tops/dbg/dbg.v` + `devices/std-uart/*`，**不进公共 `rtl_srcs`**）；新增 `board_extra_srcs` 给板卡挂额外源文件 | ✅ 已实现 |
| **新增** `tops/dbg/pico_dbg_top.v` + `dbg.cst` + `Makefile` | 板级顶层与约束：`clk 4 / rst 88 / dbg_rx 70 / dbg_tx 69 / gpio[7:0] 79/86/49/55/48/51/54/56 / uart1_rx 74 / uart1_tx 73`；Makefile 用 `board_extra_srcs = $(dbg_srcs)` 把 DM 并进源文件清单，`extra_flags := -D DBG $(user_flags)` 固定开调试 | ✅ 已实现 |
| **新增** `tops/dbg/dbg_host.py` + `prog/blink_2x.s`、`prog/blink_half.s` | 主机侧**一个**脚本，两个角色：① 验收自检（链路 / 停机互斥 / RAM 的 byte_en 隔离与越界 / 整笔重传）；② 分时换程序 —— 每支都是 `HALT → BURST_W → 逐字节回读 → RESET → 跑 N 秒`。默认那两支里 **`blink_2x.s` 与 `gpio_blink.s` 只差 2 个字节**（偏移 10/30 的延时立即数，两份都 44 字节），所以 LED 节奏的变化只可能来自那一笔下载（`blink_half.s` 是另一回事：48 字节、延时改成用 jal/jalr 调子程序）。另有 `--dark` 判定测试（全 0 → LED 停闪 → 自动恢复）与 `--restore` | ✅ 已实现并在板上跑通（18 项，0 次重传） |

**P3 已实现**（按 §3.1b 的时钟使能路线；这一列的行就是本次落地的全部改动）：

| 文件 | 改动 | 量级 |
|------|------|------|
| `rtl-design/cpu_2bus_ver.v` | ✅ `ce` 端口下发给子模块；`dbg_idx`/`dbg_val` 侧带状态口（r0–15 走 `regA/regV`，其余 32 选 1 mux）；`regf` 的 `wa/we/wd` 调试 mux；`rf_ce = ce \| dbg_rf_we`；把 `dbg_mpc`/`dbg_past_pc` 引出去 | 中 |
| `rtl-design/mcode_ctrl_v2.v` | ✅ 加 `ce`（`mpc`/`entry` 在 `negedge`，`opcode`/`ctrl_signal`/`get_instr_opcode` 在 `posedge`）+ `dbg_mcrst`（`SET_PC` 之后把 `mpc/opcode` 复位回取指公操作） | 小–中 |
| `rtl-design/regf.v` | ✅ 保留 `regA/regV`（只接线）；写口加 `ce`；**时钟从 `posedge ~clk` 改成 `negedge clk`**（沿相同，只是好让 `ce` 门住） | 极小 |
| `rtl-design/pcptr.v` | ✅ 加 `ce_pc` + `dbg_pc_we/dbg_pc_val`（`SET_PC`）；同样 `posedge ~clk` → `negedge clk` | 小 |
| `rtl-design/instr_reg.v` / `alu.v` / `mul32.v` / `div32.v` | ✅ 加 `ce`（两个沿上的内部状态都盖住 —— `mul32`/`div32` 正是"逻辑冻结拦不住"的那两处） | 小（逐个） |
| `rtl-design/soc_v2.v` | ✅ `cpu` 例化改传 `clk` + `ce`，撤掉 `cpu_clk` 门控与 `BUFG`；新增 DM↔CPU 的调试线束；`!DBG` 时输入绑常量（**输出不能绑**，见下） | 小 |
| `tops/dbg/dbg.v` | ✅ `ID`/`STAT`/`DMCFG`/`RREG`/`WREG`/`SETPC`/`STEP`/`RUNTO`/`ABORT`/`BURST_R`/`REGDMP`/`BP_*`；4 槽断点比较器；步进/运行 FSM；看门狗；异步事件上报（带空闲闸） | **主要工作量** |
| `tops/dbg/Makefile` | ✅ 去掉 `-D BUFG_CLK` | 小 |
| `tbs/dbg-tb.v` | ✅ 新增 43 项（55–97）：`ID`/`STAT`/`RREG`/`WREG`/`RDONLY`/`REGDMP`/`BURST_R`/`BPSET`/断点命中/`STEP` 三粒度/`SET_PC`/watchpoint/看门狗/`ABORT` | 中 |
| `tops/dbg/dbg_host.py` | ✅ 新 opcode 与语义化方法（`rreg`/`wreg`/`step`/`burst_r`/`regdump`/`bp_*`/`stat`…） | 中 |
| `tops/dbg/myrisc32-none-abi-dbg.py` | ✅ REPL：`r`/`p $pc`/`si`/`smi`/`scy`/`b`/`bw`/`br`/`jump`/`runto`/`abort`/`wd`/`x`；`c` 默认等停机并报原因；大段 RAM 读走流式 | 中 |

**两个合成期才暴露的坑，记在这里**：

1. **`!DBG` 分支里不能给 CPU 的*输出*绑常量。** `dbg_state`/`dbg_past_pc`/`dbg_mpc`
   是 `cpu` 的**输出**，我最初在 `soc_v2` 的 `!DBG` 分支里也把它们声明成 `32'h0` ——
   两个东西同时驱动同一根线，yosys 直接报
   `Cell port ...cu.dbg_past_pc is driving constant bits`。
   iverilog 不报（它容忍），所以**只有跑一次 `synth_gowin` 才发现**。
   教训：`make check`（iverilog elaborate）挡不住这类"多驱动"，
   改完 RTL 至少要跑一次真正的综合。
2. **`dbg_past_pc` 必须用 CPU 内部的 `past_pc`，不是 `pc_pointing`**（见 §3.7）。

注意这一列**仍然没有** `mctrl_signal_bitmap_v2.vh`。另外 §3.1 那个"逻辑冻结拦不住
`div32`/`mul32`"的老问题，在时钟使能路线下是靠**冻住它们的内部状态**解决的
（不是靠 `stall` 逻辑），所以也不需要给微码加新的 `wtype`。

P4（`mcode_ram` 双口 + `MC_WRITE/READ`）仍然是独立的一块，与 P3 不冲突。

调试基础设施整体用 `` `ifdef DBG `` 包住，默认综合结果与加调试之前一致，出问题可以一键退回。
`dbg` 的 UART 没有另写（原计划是新增 `debug/dbg_uart.v`）：`devices/std-uart` 里那两个引脚级实现
已经为这个用途写好了，直接复用，也省得再维护一份。

---

## 5. 与现有仿真调试器统一

这是能省最多力气的一点。现在 `tbs/debugger-v2/tb.v` 的架构是"**时钟由 initial 块里的许可驱动**"（`cat > fifo` 喂命令，`$fgets` 阻塞）。上板后 CPU 时钟必须自由运行、由 DM 决定停走，两者语义不同，会导致 sim 里验过的东西板上不成立。

建议改成 **DM 为唯一节拍源**：

```
仿真：always #5 clk = ~clk;          // 自由运行
      输入源 = 引脚级 UART 主机模型（tbs/dbg-tb.v）
      被测对象 = soc + dbg（真实 RTL，-D DBG）
硬件：clk = 板载时钟自由运行
      输入源 = 调试 UART（pin 70/69）
      被测对象 = soc + dbg（同一份 RTL）
```

> **已实现，但取了更省的一条路**：`tbs/dbg-tb.v` 没有走 VPI FIFO，而是照
> `tops/uart-mem/uart_mem_tb.v` 的办法写了一个**引脚级 UART 主机模型**（`host_send`/`host_recv`
> 直接按位周期驱动 `dbg_rx`），并且**下载镜像由汇编器现场生成**（Makefile 里
> `gpio_blink.s → $(SIM_DIR)/dbg_program.hex`，tb 用 `$readmemh` 读）。好处是：
> 不需要 socket / VPI 任何新基建，而"帧格式 + 字节序 + 时序"被完整覆盖 ——
> 唯一没被覆盖的就是物理链路本身，而那条链路已经由 `tops/uart-mem` 在板上验过了。

这样：

- `dbg` 可以在 iverilog 里完整自测（`make dbg-sim`，39 项），**上板前先把调试器自己调通**；
- 主机 CLI（`mrdb`）一份代码，仿真和板子共用同一套命令语义；
- 现有的 `test_dbgr.sh` / `demo_regression.sh` 可以改造成回归脚本；
- `force`/`release` 那套层次引用（`soc.cu.mc.step`）正式退役，改为 DM 端口，仿真与硬件行为一致。

---

## 6. 分阶段路线图（每阶段可独立验收）

| 阶段 | 内容 | 验收标准 | 状态 |
|------|------|---------|------|
| **P0** | 帧协议 + `dbg_uart` + `dbg_module` 骨架；`PING` | iverilog 里 ping 通 | ✅ 帧/链路/`PING` 通（用 `tops/uart-mem` 那套 10 字节帧，不是 CRC16）；主机 CLI 还没写 |
| **P1** | 停机 + 状态导出（PC/mpc/opcode/寄存器读，全部只读）；`STEP_CYCLE` | 能 halt；能读回 PC 与 r1–r15 | 🟡 停机（掐时钟）已实现并在 sim 里验过（停机期间 `cpu_clk` 沿计数不涨）；**状态导出未做** —— 这是上板前最该补的一步 |
| **P2** | DM 总线主机 + 流式 `MEM_WRITE` | **主机下载程序 hex 到 RAM 并运行 → 不再重综合**（第一个大收益） | ✅ **已上板验通**（`cd tops/dbg && make just_run` 后 `python3 dbg_host.py`）：两支 blink（2× / 1/2 频率）轮流下载、逐字节回读全等、各跑 5 秒，LED 节奏跟着变；`--dark` 再证明"下载全 0 → LED 停闪 → 装回真镜像 → 又闪"。全程同一个比特流 |
>
> **上板踩过的两个坑（2026-09-30 实测，`dbg_host.py` 现在都会自己处理）**
>
> 1. **BL616 控制台**：板载 BL616 除了做 USB-UART 桥，自己还有个 shell（提示符
>    `TangNano20K />`，命令有 `pll_clk` / `chip_id` / `choose` / `reboot` …）。
>    串口上发 `0x18 0x03 0x0d` 就进去了 —— ⚠ 必须**分三次写、中间留 ~0.15s**，
>    一次 `write` 把三个字节连发是进不去的。**进去之后 FPGA 的 UART 就不通了**：
>    主机发的二进制帧被 shell 当命令吃掉，症状是 PING 一直失败、或回一堆 `ESC[0m`
>    转义（看着很像"端口/波特率不对"，方向完全错）。
>    出来要敲 **`choose uart`** —— 实测真正起作用的就是它；
>    文档/网上那句"按 Ctrl+X Ctrl+C 进/出终端"作为**退出**手段是不可靠的。
>    `dbg_host.py` 打开串口后会先自检，是控制台就自动敲一次 `choose uart` 切回。
>
> 2. **`RAM_LIMIT` 与 scratch 地址**：内存窗口是 `[0x0000, 0x7FFF]`，
>    `0x8000` 起是未分配空洞。`dbg_host.py` 的 scratch 原先是 `0x8000`，**正好等于**
>    `dbg.v` 的 `RAM_LIMIT` → 被（正确地）回 `BAD_ADDR`，而同一个脚本另一处又断言
>    `sb(RAM_LIMIT)` 必须报 `BAD_ADDR` —— 前后自相矛盾。P0 改内存图时改了 `dbg.v`
>    却漏了这个常量，从 `bcb8292` 起这条永远失败。已挪到 `0x7FF0`（`data4` 末尾，
>    最大用到 `0x7FF8 < 0x8000`）。
>    **2026-10-17 更新**：data1-4 加深到 8K 后 RAM 是 `[0x0000, 0xBFFF]`，
>    `dbg_host.py` 的 `RAM_LIMIT` 改成 `0xC000`；`0x7FF0` 现在落在 data2 里，仍然有效。
| **P3** | 见下面细分的 P3.0–P3.4：时钟使能 → 状态导出 → 断点单步 → watchpoint → 写寄存器 | 能看现场、能下断点、能单步、能改状态 | ✅ **仿真全通**（`make dbg-sim` 98 项；IPC 表逐字节不变；12 支 `run_*.sh` 全 PASS）；⏳ 待上板综合 |
| **P3.5** | 调试控制台：CSR 15 + DM 的单字节 pending + `0x04 CON` + 程序侧 `dbg_con.h/.s`（§3.8） | 下载一支打印 `"Hi\n"` 的程序、RESET 后主机能把字符收回来；没有重复上报 | ✅ **仿真全通**（`dbg-sim` [103]–[109]）；⏳ 待上板 |
| **P4** | `mcode_ram` 双口可写 + `MC_WRITE/READ` + `oem` 可写 | **改一段微码 → 下载 → 上板生效，不重综合**（第二个大收益）；并用 §3.6 的 `wtype_dbg` 做微码断点 | ⬜ |
| **P5** | 环形 trace 缓冲（pc/mpc/opcode/总线地址）；`TRACE_DUMP` | 能抓"跑飞前 N 步"的现场 | ⬜ |
| **P6** | 主机侧 GDB RSP stub（`g/G/m/M/Z0`……） | `gdb` 直接 attach；源码级断点靠汇编器符号表 | ⬜ |

P0–P2 是"能用"（P0/P2 已通，P1 只差状态导出），P3–P4 是核心收益，P5 解决单步太慢、太扰动现场的问题，P6 是体验。

**P3 细分成五步，每步独立可上板**（依赖关系是串的，但每一步自己就能验收）：

| 子步 | 内容 | 依赖 | 验收 |
|------|------|------|------|
| **P3.0** | **停机机制换时钟使能**（§3.1b）：加 `ce`、撤门控时钟与 `BUFG` | 无 | ✅ IPC 表逐字节不变；12 支 `run_*.sh` / `dbg-sim` 全过 |
| **P3.1** | `ID` / `STAT` + 侧带状态口 + `REG_READ` / `REG_DUMP` + `BURST_R` | P3.0 | ✅ 仿真：`REGDMP` 的 16 个字与逐个 `REG_READ` 逐位相同；`BURST_R` 载荷 + 尾 `{status,sum}` 全对（[66]/[67]） |
| **P3.2** | 4 槽断点 + `STEP`（三粒度）+ `RUN_UNTIL` + 异步事件 + 看门狗 + 打断 | P3.1 | ✅ 仿真：断点停在 PC=0 / `mpc==1`（[70]–[73]）；`STEP_INST 1` 后 `CUR_PC` 正好 0x4（[74]/[75]）；看门狗（[88]）与 `ABORT`（[92]）都能停 |
| **P3.3** | 数据 watchpoint | P3.2 | ✅ 仿真：`SET_PC` 到那条 `sw`，写 `0xFFFF_F800` 命中 `WP_WRITE`（[84]）。微码断点（§3.6）仍未做 |
| **P3.4** | `REG_WRITE` / `SET_PC`（逐元件 `ce` 精确落笔，§3.4） | P3.0 | ✅ 仿真：写 r5 后读回、邻居 `r6` 不变（[60]–[62]）；写 r0 / PC 窗回 `RDONLY`（[63]/[64]）；`SET_PC` 后 `PC=4` 且 `mpc=0`（[79]–[81]） |

**先做 P3.0 而不是先加功能**：它是纯等价变换、有现成回归网兜底，而且是后面
每一步的地基 —— 不先换掉门控时钟，P3.2 的断点比较器一上来就要处理跨时钟域，
P3.4 更是**根本做不到**（§3.1b 第 3 条）。顺序反过来会白做两遍。

**顺手要补的小东西**：`RESET` 目前只复位 CPU、不复位从机（见 §7.12），
换程序时外设是"脏"的。v2 命令表已经给它留了 `flags[0]=1`（连从机一起复位）。

---

## 7. 针对本设计的风险与坑

1. **字节间超时不能按 clk 拍数给**（本次踩出来的，最值得记的一条）。第一版把帧内超时定成 400 拍，
   现象是**帧永远收不满**：13.5MHz/115200 下一位周期是 117 拍、一个字节是 1170 拍，
   400 拍连一个字节都跨不过去 —— 每收完一个字节、下一个还没到，超时就把半截帧清了，`fcnt` 永远回 0。
   现在阈值改按**位周期数**给（`TMO_FRAME_BITS = 16`），并在参数处注明两端都必须 **> 10**。
   这个错与时钟频率、波特率都无关，是逻辑上就错的。教训一般化：
   **凡是"按时间数拍"的参数，只要它跟波特率有关，就必须用位周期当单位**，否则换个 `RELOAD` 就失效。
2. **微码 BSRAM 双口推断**（P4 的最高风险）。`mcode` 1024×32、`oem` 256×16，必须落 BSRAM 不能落 LUTRAM。综合后**一定看 `nextpnr` 报告**。若推断失败，退路是把 `mcode_ram` 写成单口、只用自由时钟，地址在 `mpc` 与 DM 写地址之间 mux——因为停机时 CPU 不需要读微码，写优先完全安全。
3. **门控时钟的质量**（选掐时钟之后，这条顶替了原来的"双沿时钟"）。`cpu_clk = clk | debug_stop`
   不产生毛刺、也不给 CPU 多一个"早沿"，**全靠 `debug_stop` 是 `clk` 上升沿打出来的寄存器**。
   若它变成组合逻辑或异步（比如直接取 UART 帧译码的输出），门控就会在 `clk` 为低时提前拉起，
   等于给 CPU 插一个相位不对的上升沿，它会在那一刻采到从机正在变化的 `ready/done`。
   同理 **DM 必须吃自由时钟**，不能和被门控的 CPU 共用 —— 否则它没法把自己停掉的时钟再放开
   （这与"让 MCU 提供主时钟"是同一个雷，见 `debug-system-mcu-bridge.md` §6.1）。

   ⚠ **还有一条，实测才暴露出来：门控结果必须推上全局时钟网。**
   `clk | debug_stop` 在布线器眼里只是**一个或门的输出**，不挂全局缓冲就按普通走线布，
   同一时钟到不同列的到达时间能差到 ~2ns。27MHz 直连 + DM 的那次 PnR 直接**出不了比特流**：

   ```
   ERROR: Hold/min time violation for clock 'posedge soc.cpu_clk'
     clk-skew -1.96   Net soc.cpu_clk (41,16) -> (29,31)
                      Sink soc.cu.data_temp[1]_DFFRE_Q_24.CLK
     clk-to-q  0.20 / routing 1.44 / hold -0.01
     总计 -0.32 ns
   ```

   修法是把门控结果接一拍 **BUFG**（"先门控、后全局缓冲"是标准做法）。板级 Makefile 用
   `-D BUFG_CLK` 打开；仿真走 `rtl-design/sim_cells.v` 里的纯连线替身，两条路语义相同
   （跨列偏斜本来就是仿真看不见的纯物理现象）。
   同一个坑在 `pico_dbg_top.v` 的 CLK_DIV2 那条路上已经踩过一次（`clk-skew -0.85ns`）——
   **"拿 fabric 信号当时钟"在这块板子上是重犯错误。**

   > **P3.0 起这条路被整条撤掉**：§3.1b 换成时钟使能之后没有 `cpu_clk` 这个网，
   > 偏斜问题从根上不存在，`-D BUFG_CLK` 与 `sim_cells.v` 里的 `BUFG` 替身都退成历史。
   > 上面这段记录保留，是因为它是"为什么不再用门控时钟"的直接证据 ——
   > 不是理论顾虑，是这块板子上**真的出不了比特流**。
4. **CPU 冻结时在途的那笔事务会被重放**。停机瞬间若 CPU 正卡在 `req_valid=1` 等 `done`，
   恢复后它会用冻结的地址/写数据把那笔事务重发一次。对内存幂等、无害；
   但若恰好停在"写中断控制器"这类**非幂等寄存器**的瞬间就会多写一次。
   要彻底避免得先让 CPU 走到微指令边界（§3.5 的 `STEP_MICRO` 语义），本轮不做。
5. **未译码地址从响应上看不出来**。`north_bridge_v2.v` 的 `decide_resp` 把
   `sel==0`（未译码）和 `|viol`（所有权违规）**合并**成同一个错误事务
   （`ready=1, done=1, rdata=0`），主机分不清"读到 0"和"这里根本没东西"。
   所以北桥额外给出 `h0_nodev` / `h0_viol` 两根组合信号，DM 靠它们判定。
   （历史做法是 DM 自己查 `RAM_LIMIT` —— 用"连续前缀"去近似"已分配"，在碎内存图下
   是钝尺子，且等于把译码表抄第二份。已废弃。）
6. **流式块中途超时必须回包**。丢一个字节会让 DM 一直等第 `len` 个字节。
   帧收了一半超时可以静默丢帧（等主机重传），但流式块不能静默 —— 主机在等响应，不回它就死等。
7. **BRAM 资源**。`hsb_ram` 是 64KB×8 ≈ 512Kbit，在 GW2AR-18 上要吃掉约 29 块 BSRAM（共 46 块），已经是大头。微码 2 块、oem 1 块还行，**trace 缓冲要省着用**（例如 512×64b = 2 块），别一上来就 4KB 深。
8. **时序**。`tops/pico_top.v` 注释里写明 fmax ≈ 26.5MHz 而输入 27MHz 已属临界。
   DM 的输出本来就是寄存器、主机口 mux 只有一级 LUT，代价不大。
   **实测**（`cd tops/dbg && make bit` 出比特流）：`soc.cpu_clk` 的 fmax = **26.54 MHz**，
   与加调试之前记的 26.5 MHz 基本一致 —— 时钟门控、主机口 mux 和整个 DM 没有吃掉余量；
   而实际跑的是 13.5 MHz（27MHz 二分频），余量约一倍。
   nextpnr 认得出 `clk | debug_stop` 是个独立时钟域，并检查了 `clk_div ↔ soc.cpu_clk`
   的跨域路径（最长 18.92 ns，`posedge clk_div -> negedge soc.cpu_clk`）——
   也就是说"门控只加在 cpu 上"这个约束是被工具实际看着的，不是我们自己在心里保证。

   ⚠ **上面这组数字是 13.5MHz（二分频）时代的。** 之后默认改成 **27MHz 直连**，
   同一份设计 nextpnr 报 `soc.cpu_clk` 的 fmax 只有 **21.43MHz** —— 按时序分析是超预算的，
   板上功能正常但属于"能用不稳"。把门控结果推 BUFG（§7.3 那条）之后偏斜不再决定 hold，
   但没有把 fmax 拉到 27MHz 以上。**这是 P3.0 换时钟使能的第二个理由**：
   它去掉一个由工具独立分析的时钟域，也就去掉了这类"名义上超预算"的来源之一。
9. **上电微码问题**（P4 相关）。若按 §3.3 去掉 `$readmemh`，板子单独上电时微码是空的。必须让 DM 报 `mcode_loaded`，未加载时拒绝 RUN，否则表现为"上电就死"且难查。
10. **板级引脚**（已解决）。`tops/dbg/dbg.cst`：`clk 4 / rst 88 / dbg_rx 70 / dbg_tx 69 / gpio[7:0] 79/86/49/55/48/51/54/56 / uart1_rx 74 / uart1_tx 73`。
    两处踩过的都记在 cst 注释里：`pico.cst` 的 `rst = 87` 是错的（官方验证过的是 88）；
    调试串口用 70/69（`tops/uart-mem` 实测）。不引 LED 是为了让引脚表跟 blinky 只差一个 rst ——
    `gpio` 本身就是 LED0，够当「下载的程序跑起来没有」的观察点。
11. **非侵入式读取**（CPU 运行时读内存）需要总线仲裁，本期不做；等 P5 的 trace 缓冲落地后，很多场景就不需要了。
12. **`RESET` 只复位 CPU，不复位从机**（`soc_v2.v` 里 `dbg_cpu_rst` 只或进 `cpu` 的 `rst`）。
    语义上是"复位的是 CPU，不是整板"，但在"下载一支新程序从头跑"这个用法下，
    外设状态是**脏**的：`gpio_reg.odr`、`intr_ctrl` 的挂起位都保持 RESET 之前的值。
    上板时这条被现出来了 —— 下载全 0 再 `RESET` 之后，LED 是"**不再变化**"而不是"灭"，
    因为 `odr` 还是上一支程序留下的值。两个选择：把从机也并进 `dbg_cpu_rst`，
    或者另给一条 `RESET_ALL`；本轮先保持现状并写在这里。

13. **时钟使能路线的风险面**（P3.0）。它把"停机"从"一个门控对全部时序逻辑生效"
    变成"每个 `always` 块各自带 `ce`"，于是**漏加一个就是"半冻结"** ——
    这正是 §3.1 当初否掉"逻辑冻结"的理由，现在又反过来要面对它。
    差别在于：这次是**纯加性**的（`ce=1` 时逐位不变），所以能靠现成回归网兜住。
    三条必须守住：
    - **验收判据是 IPC 表逐位不变**，不是"LED 还会闪"。`test-instr/autotest/tb.v`
      已经在逐条统计每种指令的拍数，任何一处漏加 `ce` 都会让某个档位的数字变掉。
    - **两个沿都要盖**。`regf`/`pcptr`/`instr_reg`/`mpc`/`div32`/`mul32` 有一半在 `negedge`，
      只给 `posedge` 加 `ce` 会得到"停机时内部还在动"的假象。
    - **`mul32`/`div32` 是最该盯的两处**。它们的 `start` 是 `operate` 的组合函数，
      逻辑上拦不住，只能靠冻内部状态 —— 而这两块又在 `negedge` 上跑自己的 FSM。
14. **断点比较器的路径**（P3.2）。**如果先做 P3.2 再做 P3.0**，比较器就是
    `cpu_clk` 域（`mc_mpc`/`past_pc`）→ `clk` 域（停机寄存器）的组合路径，
    nextpnr 可能把它们当两个异步域，必须补 SDC 把 `cpu_clk` 声明成由 `clk` 产生的同频时钟。
    **P3.0 之后这个问题不存在**（同一个 `clk`），但比较器仍是"半个周期内必须出结果"的
    紧路径（27MHz 下 18.5ns，静态看余量很大），改完仍要看一次时序报告。
    这也是把 P3.0 排在 P3.2 前面的原因之一。
15. **运行类命令不幂等，所以不能靠重传**（P3.2）。`RESUME` / `RUN_UNTIL` / `STEP`
    的结果依赖执行历史，重发会从新位置继续跑。可靠性靠三条：
    运行看门狗（`RUN_TMO`）、任意字节打断（`ABORT`）、以及事后用 `STAT` 读停机原因。
    ⚠ 边界情况要专门仿真：**打断字节正好落在帧边界上**，以及**打断发生在
    "已经命中但响应还没发完"时** —— 后者必须保证不会既回 `ABORT` 又回命中事件。
    规则定死：**命中优先级高于打断，且一次运行只产生一个终止原因**。
16. **`BURST_R` 是一段半双工独占期**（P3.1）。DM 发载荷期间主机**不能说话**；
    用户手快敲进去的字节会被丢掉（这是现有"发响应和做事务期间到达的字节直接丢掉"
    那条流控的自然延伸）。主机侧要注意：`x/4096x` 这种大 dump 期间必须**关掉 stdin 的读**，
    否则终端里的按键会被 host 脚本当成流的一部分发出去。
    尾字节的解析也要写对：**载荷后面还有 1 个字节**，漏读它下一帧的帧首就会错位 ——
    而这个错会表现成"命令随机失败"，很难查。`REG_DUMP`（`0x42`）的形状与 `BURST_R` 完全一致，
    两条命令共用同一段流式发送 FSM，但**尾字节的坑要各测一遍**（一条读总线、一条不读总线，
    走的是两个不同的数据来源）。

---

## 8. 一句话总结

> 用"**停机**"（板上现版是掐 CPU 时钟；P3 起改成时钟使能，见 §3.1b）拿到一个状态静止、
> 可以慢慢读、还能原地继续的 CPU；
> 用"**soc 里的主机口 mux**"让调试模块在 CPU 停住时当第二主机去读写 RAM、下载程序；
> 用"**可写微码 BSRAM**"把微码变成可热更新的固件层；
> 用"**专用侧带状态口**"（`regf` 的 `regA/regV` + 32 选 1 mux）把 PC/寄存器/微地址一次读出来；
> 用"**把停机点钉在 `mpc == 1`**"这一条，让断点、单步、`RUN_UNTIL` 收敛到同一个
> 总线干净、PC 指向"即将执行的指令"的状态；
> 再用一条**带校验和与整条重传的 UART 帧协议**（事件用 `status ≥ 0x80` 区分）把这些串到主机上。
> 最小闭环（停机 → 流式下载程序到 RAM → 复位重跑）已经落地并在仿真里端到端验过
> （`make dbg-sim` 54 项）；仿真与硬件共用同一份 `dbg`，调试器自己先在仿真里被调试通过。
>
> 下一步（P3.0–P3.4，§6）的顺序是**先把停机机制换成时钟使能**，再加状态导出、断点单步、
> watchpoint、写寄存器 —— 顺序不能反，因为"写寄存器"在门控时钟下**根本做不到**。
