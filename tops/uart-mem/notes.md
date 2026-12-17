# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `tops/uart-mem/Makefile`

### 原第 1–29 行

> Tang Nano 20K —— UART 控内存 原型 (字节读写) + 仿真自查
>
> cd tops/uart-mem && make            仿真自查 -> PASS/FAIL (不需要板子)
> cd tops/uart-mem && make check      只做 elaborate, 查语法/连接
> cd tops/uart-mem && make bit        综合+布局布线+打包 (产物默认在 /tmp, 见下)
> cd tops/uart-mem && make bit build_save=1   产物落到 build/ 留档
> cd tops/uart-mem && make just_run   下载到 SRAM (掉电即失)
> cd tops/uart-mem && make flash      烧到 Flash (掉电保留)
> cd tops/uart-mem && make clean
>
> 源文件清单、工具链、Gowin 规则(bit/synth/pnr/pack/check/just_run/flash/clean)
> 都在仓库根 Makefile 里, 本文件只描述板级差异 —— 与 tops/blinky 同一套写法。
> 相对路径以「执行 make 的目录」为基准, 故须在本目录内执行。
>
> 与 tops/blinky 的差异只有四处:
> 1. rtl_srcs 整份换掉: 只要"本原型 + legacy/uart/uart-tx + 内存", 不要 CPU。
> 根 Makefile 里 rtl_srcs 是可覆盖的(?=), 且在 include 之前赋值, 综合规则的
> 依赖列表(board_srcs)就会用上这一份 —— 不需要在本目录重复一遍综合配方。
> 2. prog: virt_sram.v 把镜像路径硬编码成 $readmemh("/tmp/main.hex"), 综合配方
> 会先把 $(prog) 拷过去。本原型不预置镜像(内容由 UART 写入), 指向任意一份
> 已存在的 hex 即可; 这样也顺带绕开了根 Makefile 里"汇编 gpio_blink.s"那步。
> 3. sim 是本目录独有的目标(根 Makefile 没有)。
> 4. 产物名字前缀: 根 Makefile 默认 pico(blinky 用的), 本原型换成 uart_mem_top。
> 目录不在这里写死 —— BUILD_DIR 由根 Makefile 按 build_save 决定:
> 默认 /tmp/myrisc-build/uart-mem/ (tmpfs, 不落盘)
> build_save=1 -> 本目录 build/ (与以前一致)
>
> 注意: 根 Makefile 里写死了 all: $(bit_file), 所以 `make all` 是"出比特流";
> 默认目标由下面的 .DEFAULT_GOAL 改成 sim, `make` 无参数时跑仿真。

## `tops/uart-mem/decd.v`

### 原第 1–19 行

> decd.v -- 调试链路 op 译码器（纯组合）
>
> 只干一件事: 判断一个字节是不是**已知的 op**。
>
> 唯一的用途是帧首重同步: DM 在"帧首"位置收到 !known 的字节就直接丢弃、留在帧首,
> 于是线路上的杂字节会被一个个吃掉, 直到看见真正的 op（见 uart_mem_core.v:181-198）。
> 这也是为什么 known 集合要**尽量小**: 集合越小, 杂字节被误认成 op 的概率越低。
>
> 本版（字节读写）只有 3 条命令:
> 0x00 PING      链路存活
> 0x10 LB        读一个字节
> 0x20 SB        写一个字节
>
> 编号取 0x10/0x20 而不是 0x01/0x02, 只是因为高 4 位当"类别"、低 4 位留白,
> 以后同类命令可以放在同一段里。
>
> 要加命令就在下面 case 里加一行 —— 帧层、响应格式、主机解析都不用动。

## `tops/uart-mem/uart_mem_core.v`

### 原第 1–41 行

> uart_mem_core.v -- UART 控内存的调试原型（字节读写版）
>
> 这个模块就是"调试器本体"（DM）的最小形态，把整条路一次性打通:
>
> PC --UART--> uart_rx_std_impl --+
> |  (自由运行, 与状态机解耦)
> uart_mem_core -- uart_tx_std_impl --UART--> PC
> |
> |  系统总线（本模块是唯一主机）
> +--> hsb_ram
>
> TX/RX 都用 devices/std-uart 里的标准实现, 不用 legacy/uart/*
> （legacy/uart/ 那份是另一套实验实现, 本原型不依赖它, 也不改动它。）
> RX: legacy/uart/uart-rx.v 是"单次触发 + 电平检测": 每收一个字节都要重新
> 武装, 而武装动作本身有延迟, 该偏移会逐字节累积, 所以背靠背的多字节帧
> 结构上就收不了。见 devices/std-uart/uart_rx_std_impl.v 顶部的说明。
> TX: legacy/uart/uart-tx.v 的输出是组合的 `assign tx = data_buf[status]`,
> status 是 4 位计数器。它在空闲线上从 10(1010) 回到 0(0000) 时多位同时
> 翻转, 中间态会瞬时选中 data_buf[8] 或 data_buf[2] —— 两者都等于上一个
> 字节的 data[0]。上一位 data[0] 是 0 时线上就冒出一个窄低脉冲, PC 侧
> UART 把它当起始位, 整字节早采一位(0x14 收成 0x28)。见
> devices/std-uart/uart_tx_std_impl.v 顶部的说明。
> 两个替换的共同点: 采样/输出都关进寄存器, 并且不再和"总线从机"那一层耦合。
>
> 帧格式（小端）
> 请求 10 字节:  op(1) | addr(4) | data(4) | sum(1)
> 响应  6 字节:  status(1) | data(4) | sum(1)
> sum = 该帧内除 sum 自身以外所有字节之和 & 0xFF
>
> 重同步（不需要计时器）: 帧首收到不属于已知 op 集合的字节就丢掉、留在帧首,
> 于是杂字节会被一个个吃掉, 直到看见真正的 op。见 decd.v 的 known。
>
> 本版只有 3 条 op（见 decd.v）:
> 0x00 PING -> status=0, data=0x0011_4514
> 0x10 LB   -> status=0, data={24'b0, mem[addr]}          零扩展、右对齐
> 0x20 SB   -> status=0, data={24'b0, 写入的那个字节}
> P_EXEC 的 default 分支是防呆用的（known 集合和 case 分支一一对应, 到不了）。

### 原第 76–80 行

> 总线: 应答侧
> b_valid 只在 BS_WAIT 期间拉高；从机在别的时候看到的 req_valid 都是 0，
> 因此 hsb_ram 的 st_done: if(!req_valid) status = st_ready 能正常退出。

### 原第 124–127 行

> 字节时钟周期计数器: 只在"等帧"期间接收。响应期间到达的字节直接丢掉,
> 这正是停等协议要的流控（主机等响应, 不会抢发）。

### 原第 143–156 行

> 帧组装（与协议状态机解耦: 字节一到就累加/计数, 按到达次序存进数组）
>
> sh[i] 的下标直接就是"第几个到达的字节", 于是
> sh[0]    = op
> sh[1..4] = addr 的 4 个字节, sh[1] 是先到的那一个 = addr[7:0]
> sh[5..8] = data 的 4 个字节, sh[5] 是先到的那一个 = data[7:0]
> sh[9]    = sum
> 拼回就是"后到的字节在高位", 与线上小端序一一对应, 不用反着读位选。
>
> （原来是 `reg [79:0] sh` 移位寄存器: 先到的字节被推到最高位, 寄存器
> 布局是大端的, 所以拼回写成了 {sh[47:40],sh[55:48],sh[63:56],sh[71:64]}
> 这种反着的位选 —— 语义没错但很难读, 已改掉。）

### 原第 208–214 行

> 响应字节按"发送次序"存:
> txbuf[0]    = status
> txbuf[1..4] = data 的 4 个字节, txbuf[1] 是先发的那一个 = data[7:0]
> txbuf[5]    = sum
> 发送时直接用 tcnt 当下标取, 既不用移位推进, 也不用记"当前字节在最高位"。
> （原来是 `reg [47:0] txbuf`, 当前字节恒在 [47:40], 每个字节发完还要
> `txbuf <= {txbuf[39:0], 8'h00}` 左移一次 —— 同样的"最高位是队头"的大端味道。）

### 原第 228–231 行

> 总线事务定序器: 等 ready -> 拉 valid -> 等 done -> 撤 valid -> 等 ready 回 1
> b_go 由协议状态机抬起, 由协议状态机在 x_done 时撤掉。

### 原第 274–277 行

> tx_start 必须是**严格的单拍脉冲**。抬起来之后要在同一个状态里一直
> 保持到下一拍才撤, 那样发送器发完回到空闲时 start 还是高的, 会立刻
> 重发同一个字节 —— 现象就是响应前面多出一个字节(实测多了一个 0x00)。
> 所以默认先清掉, 只有 P_TXD 那一拍把它抬起来。

### 原第 307–310 行

> 读时 hsb_ram 忽略 byte_en, 直接返回 req_addr+0..3 四个字节;
> 因为窗口是从 req_addr 开始的, 被寻址的那个字节**永远在第 0 道**。
> （曾经在这里按 cmd_addr[1:0] 去抽第 k 道, 是错的: 那等于读
> mem[addr+k], 而且和写侧的错误正好对称, 写读回测不出来。）

## `tops/uart-mem/uart_mem_tb.v`

### 原第 1–47 行

> uart_mem_tb.v -- UART 控内存 原型的仿真自查
>
> 给 uart_mem_top 配一个"主机模型": 一个独立的 UART 收发器接在 uart_rx /
> uart_tx 上，位周期与 DUT 一致。于是不必上板就能验证整条路:
>
> A. PING         链路通不通、帧格式/字节序对不对
> B. SB + LB      字节写入 -> 读回，多个地址
> C. byte_en 隔离 只写 0x25, 0x24/0x26/0x27 必须还是 0
> （这条专抓"byte_en 坏了 -> 整字被写"这类错）
> C2. 不许别名     写 0x26 和 0x28 之后读 0x26 必须是 0x26 的值
> （专抓"按 addr[1:0] 选道"那种读写对称的错）
> D. sum 校验错   故意坏 sum -> status=SUM_ERR, 且下一帧仍能正常解析
> E. 重同步       先灌 3 个杂字节再发正常帧 -> 仍然正确
>
> 下面这几条是"上难度"的部分, 专门去戳当前协议的固有弱点:
>
> F. 噪声里夹合法 op  杂字节里只要出现 0x10/0x20, 帧首就会把它当成 op, 后面
> 9 个字节被吃掉 -> 回一个**假的** SUM_ERR 响应。主机如果
> 不校验 status/data, 会把假响应当成真响应。
> G. 十连零 = PING    op=0x00 且 addr/data/sum 全 0 时 sum 恰好是 0, 全零帧
> 完全合法 -> 线被拉低或静默出噪声时会冒出假 PING 响应。
> H. 噪声凑成合法 SB  8 位 sum 挡不住"碰巧凑对"(概率约 1/256), 噪声会被真的
> 当命令执行, 把内存写掉。
> I. 截断帧 + 重传    只发 4 字节就停: DM 没有字节间超时, 会一直等; 接着发的
> 那一帧会被吸进残缺帧 -> 必须靠重传才恢复。
> J. 背靠背两帧       响应期间 rx_en=0, 第二帧的字节被丢, 而且会留下残帧。
> K. sum 边界         0x00 / 0xFF 两个端点的帧都要能被正确接受。
> L. 随机模糊         在 0x8000-0x8FFF 上跑 N 笔随机 SB/LB/坏sum, 与 TB 侧的
> 参考模型逐笔比对(含噪声前缀), 抓偶发的不一致。
>
> F/G/H 三条是**演示当前协议的固有性质**, 不是 RTL 的错, 所以只打印提示不判 FAIL;
> I/J 要求"最终能靠重传恢复", 恢复不了才算失败。
>
> 编译运行（在 tops/uart-mem 目录，或 make sim）:
> iverilog -D test -o /tmp/uart_mem_tb.vvp uart_mem_tb.v uart_mem_top.v \
> uart_mem_core.v decd.v \
> ../../devices/std-uart/uart_rx_std_impl.v \
> ../../devices/std-uart/uart_tx_std_impl.v \
> ../../legacy/handshake_bus_ram_64K.v ../../legacy/virt_sram.v
> vvp /tmp/uart_mem_tb.vvp
>
> -D test 是给 virt_sram 用的: 它把 64KB 数组先清零, 再 $readmemh("/tmp/main.hex")。
> 本测试只做"写->读回", 不依赖预置镜像, 所以清零就够了。
>
> 注意: Verilog-2001 没有 `\r` 转义，要写字面 CR 用 8'h0D。

### 原第 113–116 行

> 主机侧组帧发送: op(1) | addr(4,LE) | data(4,LE) | sum(1)
> bad=1 时故意把 sum 改坏, 用于测 SUM_ERR

### 原第 154–159 行

> 响应之后线上必须是空闲(高电平)。
> 这一条专抓"多发/少发一个字节"这类错: 曾经因为 DM 的 tx_start 不是严格单拍
> 脉冲, 发送器发完回到空闲时 start 还是高的, 于是把同一个字节又发了一遍 ——
> 现象是响应前面多个 0x00, recv_resp 会因 sum 不符而失败, 但看不出是"多发了"。

### 原第 210–213 行

> 重传直到成功: 用于 I/J 这类"帧被毁掉"的场景。
> 返回尝试次数 tries 和是否成功 ok_all。

### 原第 329–332 行

> 这条是专门抓"按 addr[1:0] 抽道 / 选道"这个 bug 的。那个写法读写对称,
> 所以任何"写 A 再读 A"的测试都发现不了它; 只有让两个不同的逻辑地址
> 落到同一个物理字节上才暴露: 逻辑 0x26 和 0x28 都会映射到物理 0x28。

### 原第 375–378 行

> decd 的 known 只认 0x00/0x10/0x20, 帧首重同步就是靠它。所以噪声里只要
> 出现这三个字节之一, 后面 9 个字节就会被当作 addr/data/sum 吃掉, sum 几乎
> 必然不符 -> DM 回一个**主机从没请求过的** SUM_ERR 响应。

### 原第 432–435 行

> 只发 4 个字节就停。DM 的帧组装没有字节间超时(rx_en 只在 P_WAIT 有效),
> 会一直停在 P_WAIT 等剩下的 6 个; 于是紧接着发的那一帧前面 6 个字节会被
> 吸进残缺帧, 整帧被毁 —— 只能靠重传。

### 原第 565–571 行

> 全局看门狗
> 一个命令周期 = (10 字节请求 + 6 字节响应) × 10 位 × BIT 拍
> = 16 × 10 × 64 = 10240 拍 ≈ 102 µs (仿真里 10ns/拍)
> A..L 全套约 115 个周期 ≈ 11.8 ms; 看门狗给 60 ms 的余量
> (给太大反而不好: 真卡住时要等很久才报错)

## `tops/uart-mem/uart_mem_top.v`

### 原第 1–17 行

> uart_mem_top.v -- UART 控内存 原型 的板级顶层（Tang Nano 20K）
>
> clk       pin 4    27 MHz
> rst       pin 88   按键, 按下为高（88 是官方例程验证过的脚; 87 会反复复位）
> uart_rx   pin 70   调试器 -> FPGA
> uart_tx   pin 69   FPGA -> 调试器
> led0_n    pin 15   心跳
> led1_n    pin 16   原始 rst 电平（诊断引脚稳定性）
> led2_n    pin 17   每收到一个字节翻转一次
>
> 顶层只做三件事: 复位去抖/上电复位、例化 uart_mem_core、例化 hsb_ram。
> 时钟直连 27 MHz（没有 CPU, 不受 fmax≈26.5 MHz 那条限制）。
>
> 用法:  cd tops/uart-mem && make sim     (仿真自查, 不需要板子)
> cd tops/uart-mem && make bit && make just_run

