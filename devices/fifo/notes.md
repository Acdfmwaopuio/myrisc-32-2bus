# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `devices/fifo/dual_port_mem.v`

### 原第 16–25 行

> ⚠ 时钟块里一律用**非阻塞** `<=`。
>
> 原来写的是阻塞 `=`，而 addr1/addr2 是由 fifo_ctrl 里同样用阻塞 `++` 更新的
> queue_tail / queue_head 组合驱动出来的。同一个 posedge 上，两个 always 块
> 的执行顺序在 Verilog 里是**未定义**的：
> * 若先跑 fifo_ctrl，则 queue_tail 已经 +1，本模块按**新**队尾写，
> 而读出仍按 mem[queue_head] —— 数据整体错位一格；
> * 实测 iverilog 就是这个顺序：单字节环回时 mem[0] 全是 0，字节被写进了 mem[1]。
> 硬件上"地址是被时钟边沿采到的旧值"，所以这纯粹是仿真/综合语义不一致的
> 建模错误 —— 非阻塞赋值能让仿真与硬件一致，也去掉这个顺序依赖。

## `devices/fifo/fifo_ctrl.v`

### 原第 1–13 行

> fifo_ctrl.v —— 2048 深 × 8 位 FIFO（用一块 18Kb BSRAM 的 dualport_mem）
>
> · 11 位读写指针 + 2048 深存储器 ⇒ **可用容量 2047**（满判据浪费 1 格，
> 见下面的"指针语义"）
> · 读口是**寄存输出**：rdata 比读指针晚一拍（BSRAM 的读就是同步的）
> · is_full / is_empty 是组合的，直接门 wr / rd 使能
> · buf_remain 输出**剩余可写字节数**（空 = 2047、满 = 0），给上层做
> "还能再塞几个"的判断（uart_dev 把它接到 +0x0C 的只读寄存器）
>
> 使用者：devices/std-uart/uart_dev.v 的 RX / TX 各一块。
> 自测：devices/fifo/tb.v（`cd devices/fifo && iverilog ...` 见文件头）。

### 原第 26–39 行

> 指针语义（**看名字容易反**，改之前先读这段）
> queue_tail = **写**指针（下面 dualport_mem 的 addr1 / 写口）
> queue_head = **读**指针（addr2 / 读口）
> 队尾（tail）进、队首（head）出，于是：
>
> 已用字节数   used       = queue_tail - queue_head     （0..2047）
> 剩余可写字节 buf_remain = 2047 - used                （2047..0）
>
> ⚠ 别写成 `queue_head - queue_tail`：那是 (2048-used) mod 2048 —— 方向
> 是**反的**，而且空时还会跳回 0（空=0、1 个字节=2047、满=1）。名字叫
> remain 时，调用者会按"空=2047"去判断，结果全是差一的 —— 2026-11 踩过。

### 原第 41–52 行

> 剩余可写字节数：空 = 2047、满 = 0。
> 2047 - (tail - head) 在 11 位下等价于 head + ~tail（`2047-X` 就是按位
> 取反）。这里保持"减两次"的写法，是因为实测这条锥很短（见下面"深度"），
> 没必要为省一级去改一个已验证过的表达式；真想改成单加法器就写
> `assign buf_remain = queue_head + ~queue_tail;`，逐位等价。
>
> ⚠ 是 2047 不是 2048：满判据浪费 1 格（used == 2047 即满），所以真实
> 可再写入量就是 2047；写 2048 还会撑爆 11 位端口。
> ⚠ 深度：make full 配置下实测从 queue_head/queue_tail 出发最长 10 级等效
> （到 uart_dev 的 rdata_lat / 中断聚合），全设计最差 26 级，余量充足。
> 以后若拿它去门**控制逻辑**（例如 buf_remain < watermark 直接进
> tx_ready），那条锥会变长，届时再复核或把这作者寄存器化。

### 原第 55–62 行

> 满 = 剩余可写量为 0 ⇔ queue_head == queue_tail + 1（11 位回绕）。
> 与旧写法 `queue_head == (queue_tail + 1'b1)` **逐位等价**，改成从
> buf_remain 派生只是让"满"只有一个定义。
> 回归：devices/fifo/tb.v；等价性由全 2048 种差值的扫描守住。
> ⚠ 旧注释里那个宽度坑仍然成立：如果哪天又写回 `queue_tail + 1`
> （1 是 32 位整数），比较会扩成 32 位，tail==2047 时 tail+1==2048
> 而 head 最大 2047，is_full **永远不为真** —— 队尾一回绕就把满判成
> 空、数据全丢。常量一律带宽度：`+ 1'b1` / `11'd1`。

### 原第 69–83 行

> 复位只清**指针寄存器**，存储体不复位（这不是缺陷，是 BSRAM 的物理事实）
> · 下面那个 always 块复位的是 queue_head / queue_tail 两个寄存器；
> · dualport_mem 的存储体 `mem` **没有复位路径**（BSRAM 逻辑上无法复位），
> dual_port_mem.v 里的 `initial` 只对仿真有效。
>
> 功能上不需要清存储体：空/满/剩余量全看指针，旧内容在写指针覆盖之前
> 不会被读出来；空时上层读 DATA 由 rx_req 门控（返回 0），dout 里的旧值
> 也不会被带出去。
> ⚠ 任何仿真/板测都**不要**假设"复位后 mem 是 0"或"复位后 FIFO 里没有
> 数据"—— 后者取决于**是哪个 rst**：SoC 的 rst 会清指针，而调试模块的
> 0x32 RESET 只复位 CPU（uart_dev 收的是 SoC rst），指针不动，遗留字节
> 仍然算数（2026-11 板上实测：DM RESET 后 RXREM 读回 2010）。

## `devices/fifo/tb.v`

### 原第 1–19 行

> tb.v —— devices/fifo/fifo_ctrl.v 的测试台（顶层模块名 fifo_ctrl_tb）
>
> 编译运行（在 devices/fifo/ 下）：
> iverilog -g2012 -s fifo_ctrl_tb -o /tmp/fifo_tb.vvp \
> fifo_ctrl.v dual_port_mem.v tb.v
> vvp /tmp/fifo_tb.vvp            # 波形写到 /tmp/fifo_ctrl_tb.vcd
>
> 被测契约：
> * 指针 11bit（queue_head/queue_tail）+ 2048 深存储器 → 可用容量 2047，
> head==tail 为空、head==tail+1 为满（浪费 1 格）
> * 复位后空；满时写忽略、空时读忽略；读请求后 1 个时钟 rdata 有效
> * 先入先出顺序正确，指针能跨 2047 -> 0 回绕
> * 未满时同一拍 push+pop 都生效
> * 谁读谁写由 queue_head/queue_tail 的注释与 dualport_mem 的端口连接约定，
> 本 TB 只按行为判：写进去的数据必须按先入先出顺序读出来，标志与记分板
> 一致。（dut.queue_head/queue_tail 只用来打诊断信息，白盒引用的写法与
> tbs/usart-ctrl-tb.v 里的 uc.req_done 一致。）

