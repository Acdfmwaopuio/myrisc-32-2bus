# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `devices/std-uart/uart.h`

### 原第 1–78 行

> uart.h -- 用户串口 uart_dev 的软件侧（MMIO + put/get 与几个打印助手）
>
> #include "../std-uart/uart.h"
>
> int main(void) {
> uart_init();                        // 写 DIV，按当前时钟定波特率
> uart_puts("hello\r\n");
> uart_hex(0xDEAD, 4);                // "dead"
> uart_dec(12345);                    // "12345"
> }
>
> 为什么有这个东西
> 这套打印代码本来在 **7 个程序里各抄了一份**（devices/sd-spi/*.c 五个、
> devices/mpu6050/*.c 两个）。复制粘贴的代价不是多几个字节，而是：DIV 该写
> 多少、tx_ready 是 STAT 的第几位、`uart_dec` 到底签不签名，每份都可能写得
> 不一样 —— 于是排查串口问题时先要怀疑"这个程序的串口驱动是不是又抄错了"。
> 统一到这里，程序里只剩 include。
>
> 定位
> 和 `devices/soft-spi/soft_spi.h`、`devices/soft-i2c/soft_i2c.h` 同一套路：
> C 工具链一次只编一个源文件（cproc -> qbe -> 汇编器），所以库以 **static
> 函数** 放在头里，#include 用。**它不是"软串口"** —— 收发在硬件里
> （devices/std-uart/uart_{tx,rx}_std_impl.v），这里只是寄存器包装。
>
> 寄存器（32 位访问；devices/std-uart/uart_dev.v，北桥设备 6）
> 基址 0xFFFF_F400 —— 从 r0 偏移 -0xC00，按 addr[4:2] 译码：
> +0x00 DATA  [-0xC00]  写 = 入 TX FIFO（要先等 tx_ready；FIFO 满时丢弃）
> 读 = 从 RX FIFO 取一个
> +0x04 DIV   [-0xBFC]  位周期 = DIV + 1 个 clk
> +0x08 STAT  [-0xBF8]  [0]tx_ready(TX FIFO 未满) [1]rx_req [2]tx_busy
> [3]rx_full [4]rx_empty [5]tx_empty(全部发完)
> +0x0C TXREM [-0xBF4]  TX FIFO 剩余可写字节数（**空=2047、满=0**）只读
> +0x10 RXREM [-0xBF0]  RX FIFO 剩余可接收字节数（**空=2047、满=0**）只读
> +0x14 FICAP [-0xBEC]  FIFO 可用容量常量 = 2047（不是 2048，见下） 只读
> +0x18 TXWMK [-0xBE8]  TX 中断水位：剩余可写 >= 该值时 irq_tx=1（默认 2047=排空）
> +0x1C RXWMK [-0xBE4]  RX 中断水位：已收字节 >= 该值时 irq_rx=1（默认 2047=收满）
>
> ⚠ TXREM/RXREM 是"**还能再装几个**"，不是"已经用了多少"：
> 已排队字节数 = UART_FIFO_CAP - UART_TXREM。容量是 2047 而不是 2048 ——
> 11 位指针 + 2048 深存储，满判据浪费 1 格（见 devices/fifo/fifo_ctrl.v）。
>
> ⚠ `tx_ready` 现在表示 **TX FIFO 未满**，不再是"串口空闲"。TX FIFO 有
> 2047 字节缓冲：`uart_putc` 写进去就返回，连续发送时基本不用等串口发完，
> 只有 FIFO 满（连续发了 ~2047 字节还没发走）才会卡在 `while (!tx_ready)`。
>
> ⚠ **DIV 一定要写整字**（32 位）。只写低字节会让高字节留成不确定值。
> ⚠ 引脚是 uart1_tx = pin 73 / uart1_rx = pin 74（tops/dbg/dbg.cst），
> 和调试口 dbg_rx/dbg_tx（pin 70/69，由 DM 自带）**完全无关**。
>
> 波特率（DIV 必须由软件写，这是最容易踩的一脚）
> uart_dev 的 DIV **复位值是 116**，那是给 13.5MHz 时钟用的。本板 27MHz
> 晶振**直连**，所以不写 DIV 就是错的波特率 —— 现象是"满屏乱码"，
> 而且很难想到是串口配置而不是程序逻辑。
>
> 位周期 = DIV + 1 个 clk
> 13.5 MHz / 115200  ->  116
> 27   MHz / 115200  ->  233
>
> 所以每个用串口的程序开头都要 `uart_init()`。想换波特率/时钟，
> 在 #include 之前 `#define UART_DIV_DEFAULT 233` 覆盖，或者直接写
> `UART_DIV = 233;`。
>
> ⚠ DIV 不能在收发进行到一半时改（当前这一帧的位宽会不一致）。
> ⚠ 收方向要求 DIV+1 足够大：uart_rx 的输入有两级同步触发器，采样点要落在
> 位中央就得 DIV+1 >> 2。**DIV=0 只能在仿真里配合"一个时钟一位"的模型**，
> 真机上正经链路请用 116 / 233。
>
> 打印助手为什么这么写
> 默认构建（alu.v:62）把乘除单元裁掉了，所以 `uart_dec` 用
> `(p<<3)+(p<<1)` 拼 ×10，**一条乘除都没有** —— 这里用了 `*` 就是运行期
> 直接跑飞。改这个函数时别手滑。

### 原第 111–117 行

> FIFO 剩余容量（只读）。语义：**空 = 2047、满 = 0**（"还能再装几个"）。
> 已排队字节数 = UART_FIFO_CAP - uart_tx_remain()；
> 已收未读字节数 = UART_FIFO_CAP - uart_rx_remain()。
>
> ⚠ 与 STAT 的 `tx_ready` 不重复：tx_ready 只回答"有没有空间"（1 位），
> 这两个给出**具体还能装多少** —— 做批量发送的流控窗口（例如一次 DMA 灌
> 多少字节不被丢弃）时用它们，别用 `while (!tx_ready)` 一个字节一个字节试。

### 原第 137–144 行

> ⚠⚠ **板上比特流没带 `-D USE_USART` 时，整个 uart_dev 不在设计里**（见
> tops/dbg/Makefile 的 extra_flags）。那时候这些寄存器落到北桥的未译码空洞
> —— 读回恒 0、写进去没人收。后果不是"打不出字"，而是 `uart_putc` 的
> `while (!tx_ready)` **永远出不来**：程序在第一条打印上就死住，现象是
> "LED 不闪、什么也没有"。
> 这种板上跑任何带串口的程序，都要 `#define UART_NO_TX 1` 编译（下面的
> TX 侧会变成空操作），诊断改从 RAM 里的全局变量读（boot/bootloader.c 的
> `sd_t_cmd0_r1`、`fs_vol` 那几个追踪量就是为这个留的）。

### 原第 164–167 行

> 发一个字节：先等 TX FIFO 有空间（tx_ready），再写 DATA 入队。
> FIFO 有 2047 字节缓冲，所以只有连续发很多字节（或 DMA 猛灌）时才会真的
> 等到串口把前面的发完。
> \n 不会自动变 \r\n —— 串口终端要 \r\n 就自己发。

### 原第 197–200 行

> 无符号十进制。
>
> 先把 10 的各次幂压进栈数组（用移位加，见文件头"为什么这么写"），
> 再逐位减 —— 反过来逐位取模需要除法，会被裁掉。

### 原第 261–267 行

> 接收
>
> ⚠ 定义 UART_NO_RX 可以整块去掉。头文件里的 static 函数**没有死代码消除**
> （cproc 会把没调用到的也发出来），bootloader 这种只要"能打串口"的程序
> 就得靠这个开关省掉几百字节 —— 它在 16KB 的 block0 里，见 boot/mkboot.sh。

## `devices/std-uart/uart1_test.s`

### 原第 1–87 行

> uart1_test.s -- 【用户串口 uart1】板上功能测试（**不是调试口**）
>
> 位置
> 原在 devices/uart/，2026-10-02 随那个目录一起归档（devices/uart/ 里那套
> 自己写的 uart_tx/uart_rx 已移进 legacy/uart/），本程序搬到 devices/std-uart/
> —— 它测的一直是 std-uart 那份 uart_dev，跟 devices/uart/ 没有关系。
>
> 被测对象
> SoC 里的**应用串口** uart_dev（devices/std-uart/uart_dev.v）：
> * 北桥设备 6，MMIO 基址 0xFFFF_F400 —— 从 r0 偏移 -0xC00
> +0x00 DATA  [-0xC00] 写=入 TX FIFO(要求 tx_ready) / 读=从 RX FIFO 取一个
> +0x04 DIV   [-0xBFC] 位周期 = DIV+1 个 clk
> +0x08 STAT  [-0xBF8] [0]tx_ready(TX FIFO 未满) [1]rx_req [2]tx_busy
> [3]rx_full [4]rx_empty
> * 引脚：uart1_tx = pin 73，uart1_rx = pin 74（见 tops/dbg/dbg.cst）
> ⚠ 跟调试口 dbg_rx/dbg_tx（pin 70/69、DM 自带、dbg_reload=233）**无关**。
> 下载程序走的是调试口，测试输出走的是 pin 73。
>
> 接线（PC 侧用 USB 转 TTL 串口）
> USB转TTL TX  ->  板子 pin 74  (uart1_rx)
> USB转TTL RX  <-  板子 pin 73  (uart1_tx)
> USB转TTL GND --  板子 GND
> 上位机：115200 8N1，无流控
>
> 波特率
> 位周期 = DIV+1 个 clk。板上 27MHz 晶振**直连** -> DIV=233 得 115200(+0.16%)
> ⚠ DIV 复位值是 116（那是给 13.5MHz 用的），本程序开头就改写它。
>
> 怎么用（**PC 交互是主路径**）
> 上电后先打两行说明，然后进入交互：
> * 你在串口终端里打**任何字符** -> 原样回显（同时证明 RX 与 TX）；
> LED 低 4 位跟着接收计数走，每 16 个字节自动换一行。
> * 打 **'L'（或 'l'）** -> 跑一次"TX-RX 环回自测"（备选路径）：
> 把 0x55/0xAA/0x00/0xFF/'A' 依次发出去再收回来核对，打 PASS/FAIL。
> ⚠ 它要求先把板上 **pin73 与 pin74 短接**；没短接就会打 FAIL
> （"no jumper?"），这本身也是有用信息。
> 测完自动排空 RX FIFO 回到交互，不会卡死。
> ⚠ 触发字符**小写 'l' 也认**，所以打 `hello` 这种词会被那个 'l' 截断：
> 前面的字符正常回显，到 'l' 就去跑自测、剩下的被排空丢掉。嫌烦就把
> 下面那两行 `li t3, 0x6C` 删掉，只留大写 'L'。
> * 上电**不会**再偷偷发探测字节去摸跳线（那会往你终端里塞一个 'U'）。
>
> 怎么跑
> 板上比特流必须带 `-D USE_USART`（否则设备 6 被整块裁掉，写寄存器没反应）。
> 程序经**调试口**下载（DM 走 dbg_rx/dbg_tx）：
> python3 tops/dbg/dbg_host.py --port /dev/ttyUSB2 \
> --prog devices/std-uart/uart1_test.s --secs 30
> ⚠ **认端口别认 ttyUSB 编号**，它会漂。用这个看身份：ls -l /dev/serial/by-id/
> 本机实测（2026-10-02）：
> usb-1a86_USB_Serial-if00-port0        -> ttyUSB0  CH340 外部 USB-TTL = **用户口**
> usb-SIPEED_USB_Debugger_*-if00-port0  -> ttyUSB1  板载调试器 **JTAG**（不是串口！）
> usb-SIPEED_USB_Debugger_*-if01-port0  -> ttyUSB2  板载调试器 UART = **调试口**
> 踩过的坑：在 ttyUSB1 上开 miniterm 只会收到 JTAG 的无效字节，看着像"全是乱码"，
> 其实是认错了口 —— 跟本程序、波特率都没关系。
>
> 常见现象对照
> * 完全没输出             -> 比特流没带 USE_USART / 引脚 73 接错 / 没共地
> * 有输出但全是乱码       -> 波特率：确认时钟 27MHz、DIV=233、上位机 115200；
> 或者根本没接在 pin73/74 上（见上面"认端口"）
> * 说明打出来了，打字没反应 -> RX 方向：pin 74 接错 / 上位机 TX 没接 / 未共地
> * 打字有回显             -> 收发都通（主路径通过）
> * 短接 73-74 后打 'L' 得 PASS -> 闭环全通，不依赖 PC
>
> 调用约定（本程序用 `call` / `ret` 伪指令）
> `call target` 展开成 `jal ra, zero, @target`（**PC 相对**），`ret` = `jalr zero, ra, 0`。
> ⚠ 2026-10-02 之前 `call` 展开成 `jalr ra, zero, @target`：@label 回填的是
> PC 相对偏移（S−P），而 jalr 的基址是**寄存器** —— PC 变成 "target − 本条地址"，
> 调用点不在地址 0 就必然跳错（详见 tools/assembler/src/preprocessor.c 里
> `call` 那条注释；回归是仓库根的 `make jal-tb`）。本程序是该 bug 修好之后
> 第一个真实使用 `call` 的程序。
> 寄存器分工：
> * `prints` / `lb_selftest` 是"自己用 ra"的普通子程序：调用方 `call`，返回 `ret`；
> * `lb_one` 是 `lb_selftest` **内部**调的叶子：它不能用 ra（会把 lb_selftest
> 的返回地址踩掉，而本程序不建栈），所以返回地址走 s2，调用方用
> `jal zero, zero, @lb_one`（rd=zero，不碰 ra）。
> s1 兼两个用途：跑自测时是失败个数；自测通过后置 1 = "回显已关闭（有跳线，
> 再回显就会自己收自己无限刷屏）"。

## `devices/std-uart/uart_dev.v`

### 原第 1–83 行

> uart_dev.v -- SoC 的串口设备：总线从机 + std-uart 收发 + 大 FIFO
>
> 它是 `legacy/usart/usart-controller.v`（旧片上 usart）的替换品：
> * 串口本体换成 `devices/std-uart/uart_{rx,tx}_std_impl.v`
> —— 与硬件调试模块（DM）**共用同一份实现**，少一套串口逻辑；
> * RX FIFO 换成 `devices/fifo/`（2048 字节存储、2047 可用），
> 一块 18Kb BSRAM 就装得下 —— 旧的 fifo_32B 只有 32 字节；
> * TX 也加了一块同样的 `fifo_ctrl`（2047 可用）：写 DATA 先入队，发送器
> 自己按帧取，CPU 不用逐字节等 `tx_ready`；写满时仍丢弃（与 RX 同一策略）。
> `tx_ready` 因此从 `~tx_busy` 变成 `~tx_fifo_full`（语义仍是"可以写 DATA"）；
> * 保留 `rx_req` / `tx_ready`：中断聚合与 DMA 流控（doc/dma-design.md §7.9）
> 都指着它们；另外输出 `tx_empty`（TX FIFO 空 **且** 发送器空闲），
> 给"发送完成"事件用（STAT[5] 同源）。2026-11 起中断不再是 SoC 里做的
> 上升沿脉冲，而是本模块的 irq_tx/irq_rx 两根本地电平线（水位可配）。
>
> 为什么波特率做成**寄存器**而不是 parameter
> 综合之后的实际时钟可能变（13.5MHz / 27MHz / nextpnr 报的 fmax……），
> 把分频写死在 parameter 里，换个时钟就得重编比特流。做成 DIV 寄存器之后，
> 软件按实际时钟写一个数就行 —— 上板那一刻也能改。
>
> `位周期 = DIV + 1 个 clk`（与 std-uart 的 RELOAD 语义一致，也与 dbg.v 的
> RELOAD 一致，所以那些常数可以直接搬过来）。
> 13.5MHz / 115200  ->  13.5e6/115200 - 1 ≈ 116
> 27MHz   / 115200  ->  27e6/115200   - 1 ≈ 233
>
> ⚠ 复位值是 116（= 默认 13.5MHz 下的 115200）。**换时钟必须让软件重写它**，
> 否则波特率就是错的 —— 这类错误在板上表现为"全是乱码"，很难查。
> ⚠ 请在**空闲时**改 DIV：收发进行到一半改，会让当前这一帧的位宽不一致。
>
> ⚠ **DIV 不能当"任意分频"用，收方向需要 DIV 足够大**：
> uart_rx_std_impl 的 rx 输入有两级同步触发器（抗亚稳态必需的），
> 光是这个同步就带来 1 个 clk 的相位偏差。采样点要落在位中央，就得
> 1 个 clk << 半个位周期，也就是 **DIV+1 >> 2**。
> 实测 DIV=0（位周期 1 拍）时 RX 只有约一半的帧能收对 —— 半位周期只有
> 0.5 拍，采样点正好压在跳变沿上。DIV=1 勉强能环回。
> 正经链路请用 DIV>=116（115200）或 233（27MHz/115200）。
> DIV=0 只对"TX 侧"和 baud_clk 有意义（一个时钟一位的玩具模型）。
>
> 寄存器（32 位，用 addr[4:2] 译码；基址 0xFFFF_F400 = 偏移 -0x0C00）
> +0x00  DATA   [7:0]  写 = 写入 TX FIFO（要求 tx_ready；满时丢弃）
> 读 = 从 RX FIFO 取一个字节（空则读回 0）
> +0x04  DIV    [15:0] 波特分频，位周期 = DIV+1 个 clk          复位 116
> +0x08  STAT   [0]tx_ready(TX FIFO 未满) [1]rx_req(有数据可读) [2]tx_busy
> [3]rx_full [4]rx_empty [5]tx_empty(全发完)
> [6]tx_wmk(irq_tx 条件成立) [7]rx_wmk(irq_rx 条件成立) 只读
> +0x0C  TXREM  [10:0] TX FIFO **剩余可写字节数**（2047=空，0=满） 只读
> +0x10  RXREM  [10:0] RX FIFO **剩余可接收字节数**（2047=空，0=满） 只读
> +0x14  FICAP  [10:0] FIFO 可用容量常量 = 2047                    只读
> +0x18  TXWMK  [10:0] TX 中断水位：**剩余可写 >= TXWMK** 时 irq_tx=1
> 复位 2047（= 排空才中断，8051 TI 语义）
> +0x1C  RXWMK  [10:0] RX 中断水位：**已收字节 >= RXWMK** 时 irq_rx=1
> 复位 2047（= 收满才中断）
>
> ⚠ 两个水位是"字节数"，不是百分比：TXWMK 越大表示越晚中断（2047=完全排空，
> 1535=队列里剩 ≤512 个时就中断）；RXWMK 越大表示越晚中断（2047=收满，
> 1=收到第一个字节就中断，即 8051 RI 的行为）。
>
> TXREM/RXREM 就是 fifo_ctrl 的 buf_remain（见 devices/fifo/fifo_ctrl.v 的
> "指针语义"）：**空时最大、满时为 0**，不是"已经用了多少"。
> ⚠ 2047 而不是 2048：满判据浪费 1 格，真实可用量就是 2047，FICAP 也报这个
> 值 —— 软件用 `FICAP - TXREM` 正好得到"已排队字节数"，不会差一。
> ⚠ 这三个都是只读；写它们落进 default 分支（读回 0、什么都不写）。
>
> ⚠ 与旧 usart 的寄存器布局**不兼容**：旧的是 "+0=data，+1=cfg(clk_sw)"、
> 8 位宽；现在改成 32 位寄存器、DIV 在 +4、状态在 +8。软件侧（含
> legacy/usart/*.c 与 virt-usart-term 的模型）要跟着改。
>
> 时序
> * 写 DATA / 写 DIV / 读 DIV / 读 STAT：单周期完成（ready 恒在 IDLE 拉高，
> done 与 valid 绑定）。写 DATA 只是把字节塞进 TX FIFO，不会等串口发完。
> * 读 DATA：两拍。头一拍就把 FIFO 的 dout 收进 rdata_lat，同时记下"要弹一个"，
> 下一拍 FIFO 才真的弹 —— 所以"一次读 = 恰好弹出一个字节"。
> ⚠ 顺序不能反：不能在弹出之后再读 dout（原因见下面 S_IDLE 里的注释）。
> * `req_done` 是**电平**，一直保持到 valid 撤下（与 ram_win_adapter.v 的
> 约定一致；撤早了从机会以为还有下一笔）。

### 原第 111–117 行

> 中断（两根**独立**电平线，各自可配缓冲区水位；见 +0x18 / +0x1C）
> 默认复位值 = "排空 / 收满"（8051 的 TI / RI 语义），也能改成任意水位：
> irq_tx = (FIFO 剩余可写 >= TXWMK) && !tx_busy   —— 复位 2047 => 排空
> irq_rx = (FIFO 已收字节  >= RXWMK)              —— 复位 2047 => 收满
> ⚠ 都是**电平**：ISR 必须让条件消失（写数据/读走数据/关 isr_en），
> 否则挂起位清了还会立刻重新挂起。想要"一次完成事件"就把 intr_ctrl
> 这一源配成上跳沿触发（intr_ctrl 每源都有 trig_type 位）。

### 原第 121–124 行

> 位时钟输出（周期 = 位周期）
> 给"一个时钟一位"那种串口模型当位时钟用，比如
> devices/virt-usart-term/virt_term_rx.v。DIV=0 时就是 ~clk
> （⚠ 只有收方向要求 DIV 够大，见文件头；DIV=0 发是没问题的）。

### 原第 149–152 行

> DIV / 取数据脉冲 / TX 推送脉冲
> 复位值 116 = 13.5MHz 下 115200（与 dbg.v 的默认 RELOAD 同源）

### 原第 221–230 行

> ⚠ **先收 dout，再发弹出请求**。
>
> dualport_mem 的读地址就是 fifo_ctrl 的 queue_head，两者在同一个
> posedge 上更新。**先弹出、下一拍再读 dout** 时，dout 已经在那个
> posedge 被刷成了 mem[新 head]（那格通常没写过），于是读出 0。
>
> 实测踩过：单字节环回读出来是 0，但 rx_fifo_rdata 明明是 0xA5 ——
> 正是这个竞态。
>
> 在这一拍收就没问题：此时的 dout 一定还是 mem[旧 head]。

### 原第 240–243 行

> 写 DATA：塞进 TX FIFO（满时丢弃，与 RX 同一策略）。
> ⚠ 写使能必须**恰好一拍**：req_valid 在 S_DONE 里可能还举着（done
> 是电平），所以在这里（S_IDLE，真正接受请求的那一拍）锁存数据、
> 发一拍推送脉冲；下一拍 FIFO 收下，不会因 valid 多持而写多次。

### 原第 256–259 行

> 只读：FIFO 剩余容量 / 容量常量
> 三个都取组合值直接锁进 rdata_lat（单周期完成，与 STAT 同一拍）。
> 语义见文件头：**空 = 2047、满 = 0**，是"还能再装几个"而不是
> "已经用了多少"；`FIFO_CAP - TXREM` 才是已排队字节数。

### 原第 289–296 行

> TX 侧：发送器自己从 FIFO 取字节（写侧在 S_IDLE 的 case 里）
>
> ⚠ fifo_ctrl 的读口 dout 是**寄存输出**：dout 比 queue_head 晚一拍；刚写进
> 空 FIFO 的第一个字节，要两拍后 dout 才等于它。若直接
> `tx_start = !empty && !busy`，第一个字节会把存储器里的旧内容发出去。
> 所以先等 tx_rdy（dout 已跟上队首）再起帧。多等的这 1 个 clk 相对一帧
> 的 ~10 个位周期可以忽略。弹出后 dout 同样会滞后一拍，所以 tx_rdy 清掉
> 重等 —— 那时 tx_busy 本来就还压着，不会重复启动。

### 原第 366–370 行

> 位时钟输出：周期 = 位周期 = DIV+1 个 clk
> DIV=0 特殊处理成 ~clk（周期 1 拍）—— 那正是"一个时钟一位"的老行为，
> virt_term 之类的模型在玩具速率下还能直接用。

## `devices/std-uart/uart_rx_std_impl.v`

### 原第 1–4 行

> 波特率**运行时可配**：位周期 = reload + 1 个 clk（见 uart_tx_std_impl.v 顶部
> 关于"为什么从 parameter 改成输入端口"的说明）。
>
> ⚠ 请在**空闲时**改 reload：帧中途改会让当前这一帧的位宽不一致。

### 原第 21–24 行

> 两级同步 + 边沿检测
> rx_d0 = 1 拍延迟(当前), rx_d1 = 2 拍延迟(上一拍)
> 下降沿 = 上一拍还是高、这一拍已经低 = rx_d1 & ~rx_d0
> （写反成 ~rx_d0 & rx_d1 之类会永远不成立, 这里踩过一次）

## `devices/std-uart/uart_tx_std_impl.v`

### 原第 1–7 行

> 波特率**运行时可配**：位周期 = reload + 1 个 clk。
>
> 原来是 `parameter RELOAD`；改成输入端口，是为了让软件能写"分频寄存器" ——
> 综合之后 fmax 可能变（13.5MHz / 27MHz / 别的），固定的分频就会算错波特率，
> 而上板那一刻才发现就晚了。
>
> ⚠ 请在**空闲时**改 reload：帧中途改会让当前这一帧各位的宽度不一致。

