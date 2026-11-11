# 串口（USART/UART）组件文档

> 本文档描述**当前**的串口实现。旧的 `legacy/usart/usart-controller.v` 已经不在
> SoC 里了（见文末"遗留"），寄存器布局也换过一次 —— 看到旧文档说"偏移 0 = 数据、
> 偏移 1 = cfg(clk_sw)"一律作废。

## 概览

系统里有**两条独立的串口**，它们**共用同一份串口本体**，只是外层的总线接口不同：

| | SoC 片上串口（设备 6） | 硬件调试链路的串口（DM） |
|---|---|---|
| 顶层 | `devices/std-uart/uart_dev.v` | `tops/dbg/dbg.v` |
| 基址 | `0xFFFF_F400`（偏移 `-0x0C00`）| 不占地址空间（调试通道自有协议）|
| 串口本体 | `devices/std-uart/uart_{tx,rx}_std_impl.v` | **同一份** |
| 收发缓冲 | RX / TX 各 2048 字节 FIFO（**2047 可用**）| 无（调试链路是请求-应答的）|
| 波特率 | `DIV` **寄存器**，运行时可写 | `dbg_reload` parameter |
| 面向 CPU | 32 位总线从机（北桥设备口）| 不进总线，由 DM 自己驱动 |

"共用同一份实现"是这次替换的**主要目的**：以前 SoC 一套 `usart-tx/rx.v`、DM 另一套
std-uart，两套都要维护；现在只有后者。

```
devices/std-uart/uart_dev.v          # 总线从机 + 收发 + RX/TX FIFO（SoC 的串口设备）
devices/std-uart/uart_tx_std_impl.v  # 发送器：位周期 = reload+1 个 clk
devices/std-uart/uart_rx_std_impl.v  # 接收器：两级同步 + 半比特对齐 + 中央采样
devices/fifo/fifo_ctrl.v             # FIFO 控制（RX/TX 各一块；2048 存储 / 2047 可用）
devices/fifo/dual_port_mem.v         # 那块 18Kb BSRAM
devices/fifo/tb.v                    # FIFO 自己的测试台
```

---

## 1. `uart_dev` —— 总线寄存器

地址译码用 `req_addr[4:2]`（所以窗口是 4 字节对齐的 32 位寄存器）：

| 偏移 | 名字 | 访问 | 说明 |
|---|---|---|---|
| `+0x00` | `DATA` | 写 | 入 TX FIFO 一个字节。**要求 `tx_ready=1`**；FIFO 满时这一笔直接被丢弃 |
| `+0x00` | `DATA` | 读 | 从 RX FIFO 取一个字节。FIFO 空时读回 `0` 且**不弹出** |
| `+0x04` | `DIV` | R/W | 波特分频：**位周期 = `DIV+1` 个 clk**。复位值 `116` |
| `+0x08` | `STAT` | 读 | 见下 |
| `+0x0C` | `TXREM` | 读 | TX FIFO **剩余可写字节数**：`[10:0]`，**空 = 2047、满 = 0** |
| `+0x10` | `RXREM` | 读 | RX FIFO **剩余可接收字节数**：`[10:0]`，**空 = 2047、满 = 0** |
| `+0x14` | `FICAP` | 读 | FIFO 可用容量常量 = **2047**（不是 2048，满判据浪费 1 格） |
| `+0x18` | `TXWMK` | R/W | TX 中断水位：**剩余可写 >= 该值** 时 `irq_tx=1`。复位 `2047`（= 排空） |
| `+0x1C` | `RXWMK` | R/W | RX 中断水位：**已收字节 >= 该值** 时 `irq_rx=1`。复位 `2047`（= 收满） |

`STAT` 的位定义（**都是电平，不是脉冲**）：

| 位 | 名字 | 含义 |
|---|---|---|
| 0 | `tx_ready` | `~tx_fifo_full`，TX FIFO 未满、可以写 `DATA` |
| 1 | `rx_req` | `~rx_empty`，FIFO 里有字节可读 |
| 2 | `tx_busy` | 正在发一帧 |
| 3 | `rx_full` | FIFO 已满；**此时再收到的字节会被丢弃** |
| 4 | `rx_empty` | FIFO 为空 |
| 5 | `tx_empty` | **TX FIFO 空 且 发送器空闲** = 全部发完（发送中 `tx_ready` 仍是 1，本位要等停止位发完） |
| 6 | `tx_wmk` | `irq_tx` 的条件成立（剩余可写 >= `TXWMK` 且 `!tx_busy`） |
| 7 | `rx_wmk` | `irq_rx` 的条件成立（已收字节 >= `RXWMK`） |
| 31:8 | 保留 | 0 |

**`rx_req` / `tx_ready` / `tx_empty` 同时输出成端口**，给 DMA 流控用
（`doc/dma-design.md` §7.9）。中断则走两条**独立的电平线** `irq_rx` / `irq_tx`
（水位见 `TXWMK`/`RXWMK`），接 `rtl-design/irq_map.v` 的 bit4/bit5，见 §6。

### 总线时序

| 事务 | 拍数 | 说明 |
|---|---|---|
| 写 `DATA` / 写 `DIV` / 读 `DIV` / 读 `STAT` | 2 | `ready` 只在 IDLE 拉高，`done` 是电平 |
| 读 `DATA` | 3 | 多一拍的"收 dout + 发弹出请求" |

约定与 `ram_win_adapter.v` 一致：**`req_done` 是电平**，一直保持到主机撤下
`req_valid`。撤早了从机会以为还有下一笔。

---

## 2. 波特率（`DIV` 寄存器）

**位周期 = `DIV + 1` 个 clk** —— 与 `uart_*_std_impl.v` 的 `reload`、以及 `dbg.v` 的
`RELOAD` 是同一套语义，所以那些常数可以直接搬。

| 时钟 | 波特率 | `DIV` |
|---|---|---|
| 13.5 MHz | 115200 | `116`（**复位值**）|
| 27 MHz | 115200 | `233` |
| 13.5 MHz | 9600 | `1405` |

为什么做成寄存器而不是 parameter：综合之后实际时钟会变（13.5MHz / 27MHz /
nextpnr 报的 fmax……），写死在 parameter 里换个时钟就得重出比特流。做成寄存器
之后，软件按实际时钟写一个数就行。

> ⚠ **换时钟必须让软件重写 `DIV`**，否则波特率就是错的 —— 这类错误在板上表现为
> "全是乱码"，很难查。
> ⚠ **请在空闲时改 `DIV`**：收发进行到一半改，会让当前这一帧的位宽不一致。
> ⚠ **`DIV` 不能当"任意分频"用**：`uart_rx_std_impl` 的 `rx` 有两级同步触发器，
> 光同步就带来 1 个 clk 的相位偏差；采样点要落在位中央就得 `DIV+1 >> 2`。
> 实测 `DIV=0` 时 RX 只有约一半的帧能收对。正经链路请用 116 / 233 这种值。
> `DIV=0` 只对**发送侧**和 `baud_clk` 有意义（`baud_clk = ~clk`，一个时钟一位）。

### `baud_clk` 输出

`uart_dev.baud_clk` 的周期 = 位周期。它是给"一个时钟一位"那种串口模型当**位时钟**
用的（`devices/virt-usart-term/virt_term_*.v`）。

> ⚠ 它**没有**引出到 `myrisc32_soc` 的端口。曾经有过一个 `usart1_clkout` 专为它开
> 端口，**已经彻底删掉**：一个派生时钟不该为了仿真模型占一个顶层端口，更不该占管脚。
> 要位时钟的 tb 直接层次引用 `soc.uc1.baud_clk`（`soc.uc1` 只在 `-D USE_USART` 下
> 存在，而需要位时钟的 tb 本来就必须开这个宏才有意义）。
> 受影响的 tb：`tbs/cputb-virt-term*.v`、`tbs/cputb-vterm-debug.v`、
> `tbs/debugger-v2/tb.v`。

> 旧 usart 还有第四个端口 `usart1_clkin`（同步模式下拿外部时钟当串口时钟源），
> 那些 tb 原来都写着 `assign soc.usart1_clkin = soc.usart1_clkout;`。
> 新实现直接从 `clk` 分频，这个端口**已经删掉**，相关连线也一起删了。

---

## 3. 帧格式

```
tx: ──1──0──D0──D1──D2──D3──D4──D5──D6──D7──1──
    │  │                                    │
    │  └─ 起始位（低）                        └─ 停止位（高）
    └─ 空闲（高）
```

- 8 位数据、**LSB first**、1 起始位 + 1 停止位、无校验
- 发送：空闲高 → 起始位 → 8 位数据 → 停止位 → 空闲高
- 接收：自由运行地在**下降沿**启动（不需要任何"武装"动作，所以基准永远是真正的
  下降沿，不会逐字节漂移）；半比特处复核起始位（毛刺直接丢弃）；之后每个比特
  **中央**采一次；停止位不为高则判帧错误，**不往外送**

---

## 4. RX / TX FIFO（`devices/fifo/`）

- 11 位读写指针 + 2048 深存储器 → **可用 2047**（`head==tail` 空、`head==tail+1`
  满，故意浪费一格）
- 一块 18Kb BSRAM 就装得下；旧的 `fifo_32B.v` 只有 32 字节
- 读请求后 1 个时钟 `rdata` 有效
- **满时写入被忽略**（`uart_dev` 里还额外做了一层 `rx_valid && !rx_fifo_full` 的门）

RX 用一块，**TX 也例化一块同样的 `fifo_ctrl`**（第二块 18Kb BSRAM）：

- 写 `DATA` 只入队（在 `S_IDLE` 那一拍锁存数据 + 发一拍推送脉冲），发送器自己
  按帧从队首取；`tx_ready = ~tx_fifo_full`，所以 CPU / DMA 可以成批灌
- `fifo_ctrl` 的读口是**寄存输出**（`dout` 比 `head` 晚一拍；空->非空的首字节
  晚两拍），所以 TX 侧要等 `tx_rdy`（dout 已跟上队首）再起帧，否则首字节会把
  存储器里的旧值发出去

> ⚠ `fifo_ctrl.v` / `dual_port_mem.v` 曾经有一个**仿真/综合语义不一致**的坑：
> 指针用**阻塞** `++`、存储器用**阻塞** `=`，而存储器地址就是那两个指针。
> 同一个 posedge 上两个 always 块的执行顺序是未定义的，iverilog 恰好先跑指针，
> 于是写地址/读地址整体错位一格（单字节环回时 `mem[0]` 全是 0）。现已全部改成
> **非阻塞** `<=`，仿真与硬件一致。顺带修掉了 `queue_tail + 1`（32 位整数）导致
> 的**满判据在回绕点失效**（`tail==2047` 时 `is_full` 永远为假）。

---

## 5. 数据通路（为什么要按握手来写）

```
CPU/中断/DMA ──写 DATA──► TX FIFO ──(发送器自己取)──► uart_tx_std_impl ──► tx
                            (tx_ready = ~tx_fifo_full)

tx ──► uart_rx_std_impl ──rx_valid──► RX FIFO ──► 读 DATA = 弹出队首
                                        (rx_req = ~rx_fifo_empty)
```

**RX 和 TX 现在都有 2047 字节缓冲**：写 `DATA` 只是把字节塞进 TX FIFO，发送器
自己按帧取；FIFO 满的时候再写进来的字节才会被丢弃（STAT.bit0 会提前变成 0）。
所以"内存 → TX"这类批量发送（DMA）**仍然要用 `tx_ready` 律速**，但节奏从
"每个字节等一帧发完（115200 下 87 µs）"变成"FIFO 有空位就放行"，可以成批灌。

**发送侧没有背压**：串口线上该发多久还是多久，FIFO 只是把 CPU 从
"逐字节等 `tx_busy`"里解放出来（软/硬件可以先去干别的）。

上板实测对比（有/无 TX FIFO 两块比特流，27 MHz / 115200）：**每字节 CPU 代价
2375 拍 → 66 拍（约 36×），线上持续吞吐只 +1.5%（11.36 → 11.53 kB/s），
成批发送时 CPU 占空比 100% → 2.8%**。方法与原始数据见
`doc/uart-tx-fifo-bench.md`（调试口自己的 TX 不受影响，也一并测了）。

---

## 6. 中断与 DMA

UART 有两根**独立**的中断线（电平），接线在 `rtl-design/irq_map.v`：

| 中断号 | 源 | 条件 | 复位水位 |
|---:|---|---|---|
| **4** | `IRQ_UART1_RX` | `(FICAP - RXREM) >= RXWMK` | `RXWMK=2047` → **收满**才中断 |
| **5** | `IRQ_UART1_TX` | `(TXREM >= TXWMK) && !tx_busy` | `TXWMK=2047` → **排空**才中断 |

这就是 8051 的 RI / TI 语义，只是**分成两个中断号**（不再共用一个向量，ISR 不用
再读 STAT 分辨方向）。两者都是**电平**：ISR 必须让条件消失（读走数据 / 继续写
数据 / 关掉对应 `isr_en`），否则 W1C 之后挂起位会立刻重新置起。

```c
/* 例子：想"发完一帧再拿下一帧" —— 用默认值即可（排空中断） */
INTR_ISR_VEC(IRQ_UART1_TX) = (uint32_t)uart_tx_isr;
INTR_ISR_EN |= IRQ_BIT(IRQ_UART1_TX);
/* 想流式发送、队列剩 ≤512 就来要数据： */
UART_TXWMK = 2047 - 512;          /* = 1535：剩余空间 >= 1535 时中断 */
/* 想 8051 RI 那样收到第一个字节就中断： */
UART_RXWMK = 1;
```

> ⚠ **电平**的两条使用约束：
> ① 条件成立就一直挂着 —— ISR 里没有事情可做（比如 TX 空了但也没数据要发）
>    就必须关掉这一源的 `isr_en`，否则一 W1C 就重新挂起（和当年 `tx_ready`
>    当 irq 是同一个坑）。
> ② 想要"一次完成事件"（发完一帧只进一次），把 `intr_ctrl` 的
>    `isr_trig_type` **bit5 配成 1（上跳沿）**；`test-instr/autotest/uart_tx_irq.asm`
>    就是这么配的。
>
> 以前那套 "`tx_empty` 上升沿脉冲 + 与 `exti[4]` 线与" 已经在 2026-11 删掉：
> 那是 8 位向量不够用时的借线做法，现在 16 位、一位一个源。

`own[6]`（见 `rtl-design/bus_ctrl_reg.v`）决定串口归 CPU 还是归 DMA。
⚠ 目前 `dma_ctrl` **还没有 `DREQ`/`pace` 输入**，`soc_v2` 里 `rx_req`/`tx_ready`
只接到中断线上；所以 DMA 直接写 `DATA` 是"全速灌"，**TX FIFO 满时写入被静默丢弃**。
板上实测（`doc/dma-design.md` §7.9.2、`tops/dbg/dma_uart_check.py`）：
整块 ≤2047 字节能全送达；4000 字节整块只上线 2067；分块（2×2000、块间等
`tx_empty`）可全送达，但块间要把 `own[6]` 还给 CPU 才能读 `STAT`。
DMA 的 `DREQ` 流控、以及 `doc/dma-design.md` §7.9.1 的详细限制，见那两节。

> ⚠ `tx_ready` 现在的含义是"**TX FIFO 未满**"，电平几乎恒为 1，**别**把它当
> "发送完成"中断（它已经**不再**接中断线了）。发送完成看 **irq5 / STAT[5]**；
> 需要"还能写多少"就看 `TXREM`，需要"一次灌多少不被丢"就用 `TXREM` 做流控窗口。

---

## 7. 测试

```bash
bash test-instr/autotest/run_uart.sh      # uart_dev 单元测试（49 项）
python3 tops/dbg/dma_uart_check.py        # **板上**：DMA 直接灌 TX 的三种情形（需 uart_dev/DMA 比特流）
python3 tops/dbg/uart_fifo_cap_check.py   # **板上**：+0x0C/+0x10/+0x14 三个 FIFO 容量寄存器
                                          #   （用户串口必须 pin73<->pin74 回环接线）
python3 tops/dbg/intr16_check.py          # **板上**：16 源 intr_ctrl + TXWMK/RXWMK +
                                          #   优先级 + TX 排空中断整条链（21 项，同样需回环）
cd devices/fifo && iverilog -g2012 -s fifo_ctrl_tb -o /tmp/fifo_tb.vvp \
    fifo_ctrl.v dual_port_mem.v tb.v && vvp /tmp/fifo_tb.vvp   # FIFO 自身（4160 项）
```

`uart_dev_tb.v` 覆盖：复位值、`DIV` 读写回环、单字节环回（顺带验 TX FIFO
空->非空的首字节）、多字节先入先出（连写**不等** `tx_ready`）、"一次读 = 恰好
弹出一个"、发送中 `tx_busy=1` 但 `tx_ready` 仍为 1 且可继续排队、写满 RX FIFO
（`rx_full`）、写满 TX FIFO 后 `tx_ready=0` 并恢复、保留偏移读回 0、
`tx_empty`（空闲=1 / 发送中=0 / 发完回 1，且 FIFO 还有排队字节时不许提前为 1）、
**FIFO 剩余容量寄存器**（`+0x0C TXREM` / `+0x10 RXREM` / `+0x14 FICAP`：
复位=2047、RX 满时 RXREM=0 且与白盒占用对拍、TX 满时 TXREM=0、排走一帧后=1、
排空后回 2047、写只读寄存器无效）
（共 49 项）。

> ⚠ `TXREM` 的"满"只有在**位周期足够长**时才观察得到：`DIV=1` 时一帧 20 拍，
> 比"读 STAT → 读 TXREM"两笔总线事务还短，刚判到 `tx_ready=0` 再读 `TXREM`
> 发送器已经排走一个字节了。TC9 因此用 `DIV=50`（一帧 510 拍）。
> 2026-11 实测踩过这个假 FAIL —— 不是 RTL 问题。

> ⚠ 测试里波特率取小值（`DIV=1`）只是为了跑得快；`DIV=0` 收不稳（见 §2）。

---

## 8. 遗留

`legacy/usart/` 下的 `usart-controller.v` / `usart-rx.v` / `usart-tx.v` /
`fifo_32B.v` **已经不在 SoC 实例化**（`rtl_srcs` 里也没有了），只留给
`make usart_ctrl_tb` 那条老测试。不要在新代码里引用它们。
`legacy/usart/*.c` 和 `devices/virt-usart-term/*.c` 里的示例程序已改到新的
32 位寄存器布局。
