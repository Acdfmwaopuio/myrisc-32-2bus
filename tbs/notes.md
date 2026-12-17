# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `tbs/cputb-remote.v`

### 原第 3–16 行

> MyRISC-32 Remote Debug Testbench
> FIFO-based IPC — zero CPU when idle.
>
> Protocol:
> 1. Python creates /tmp/dbg_cmd.fifo (before starting VVP)
> 2. Testbench writes initial state to /tmp/dbg_rsp.txt
> 3. Testbench opens FIFO for reading → BLOCKS until Python opens write end
> 4. Python reads RSP, opens FIFO writer → testbench unblocks
> 5. Python writes command to FIFO; testbench reads, processes
> 6. Testbench writes result to RSP file, loops back to blocking FIFO read
> 7. "quit" → $finish
>
> NEVER use %s with a reg variable — iverilog pads with spaces.
> Use string literals + format codes directly with $fwrite.

## `tbs/dbg-tb.v`

### 原第 1–41 行

> dbg-tb.v —— 硬件调试模块（dbg_top）的仿真自查
>
> 给 myrisc32_soc(-D DBG) 配一个"主机模型"：一个独立的 UART 收发器接在
> dbg_rx / dbg_tx 上，位周期与 DUT 一致。于是不必上板就能验证整条路：
>
> A. PING                       链路通不通、帧格式/字节序对不对
> B. 没停机时不许碰总线          LB/SB 在 debug_stop=0 时必须回 ST_NOT_HALT
> C. HALT 真的停住               cpu_clk 的上升沿计数在停机期间不许变
> D. SB + LB + byte_en 隔离      写 0x25，0x24/0x26/0x27 必须还是 0
> E. 越界地址要报错              北桥对未译码地址是"静默成功"，得 DM 自己查
> F. 帧内超时 + 重同步           发半帧就不发了，之后一帧必须仍能被正确解析
> G. sum 校验错                  故意坏 sum -> SUM_ERR，且下一帧仍能解析
> H. BURST_W 下载 + 校验         字节数与 16 位累加和要和主机侧算的一致
> I. RESUME 真的放开             计数恢复增长
> J. RESET 后 CPU 跑下载的程序    把 gpio_blink.s 前 4 条指令下载进去，
> RESET 之后 gpio 必须在若干拍内变 1
> V. 调试控制台（P3.5）          下载一支用 CSR 15 打字的程序，RESET 之后用
> 0x04 CON 逐字符收回；并验"不守 ready 连写"
> 时只留最后一个、丢弃计数 +2
>
> 关于 RAM 初值
> 旧 virt_sram 的 $readmemh("/tmp/main.hex") 会让"上电就有程序"，那样 J 项
> （下载之后才跑起来）就验不出东西了。现在的 wide_ram 只在 -D RAM_INIT 时
> 载入镜像（本目标不带），所以本 tb 自己**直接把 RAM 清零**（层次写）——
> 就算将来加上 -D sim 的自动清零，这里也照样对：CPU 复位后执行的全 0 字是
> 取指公操作，gpio 一直是 0 —— 于是"gpio 变 1"只可能来自刚下载进去的那几条指令。
>
> 运行（或直接 make dbg-sim）
> tools/assembler/bin/myrisc32-none-abi-as -i tops/blinky/gpio_blink.s \
> -o /tmp/dbg_program.hex -f hex
> iverilog -D DBG -D test -I rtl-design -s dbg_tb -o /tmp/dbg_tb.vvp \
> <rtl_srcs + sim_dev_srcs + dbg_srcs> tbs/dbg-tb.v
> （dbg_srcs = tops/dbg/dbg_top.v + devices/std-uart/*，见 Makefile：
> DM 自成一套放在 tops/dbg/ 下，不进公共 rtl_srcs）
> cd <仓库根> && vvp /tmp/dbg_tb.vvp
> （vvp 必须从仓库根跑：镜像用绝对路径 /tmp/dbg_program.hex，
> 而 mcode_ctrl_v2 用的是相对路径 ./data/*.hex）

### 原第 183–187 行

> 响应之后线上必须是空闲（高）。
> 专抓"多发/少发一个字节"：曾经因为 tx_start 不是严格单拍脉冲，发送器发完
> 回到空闲时 start 还是高的，于是把同一个字节又发了一遍。

### 原第 253–257 行

> 调试控制台（P3.5）的一笔传输：请求 0x04 CON，响应
> data = {丢弃计数[15:0], 7'h0, pending, 字符[7:0]}
> ⚠ 它是**读清**的（非幂等）：pending=1 时这一次就把字符取走了。

### 原第 420–423 行

> BURST_W 跨过 RAM 边界：基址 0xBFFE，前 2 字节合法、第 3 字节撞空洞。
> （2026-10-17 data1-4 加深到 8K 后 RAM 末端从 0x7FFF 移到 0xBFFF。）
> 逐字节事务的好处在这里体现 —— 不用做区间预检查，第一个坏地址自然把事务
> 打回来，count 正好告诉主机"前多少字节真的落下去了"（⚠ 不回滚）。

### 原第 602–607 行

> T2. CSR 窗口（0x20-0x2F = CSR 0-15）
> 目前只有 CSR 0 = CTX（寄存器组号）。cpu 侧见 cpu_2bus_ver.v 的
> 「CSR 文件」与 dbg_csr_* 侧带。
> ⚠ 这里同时证明一件事：CSR 写**不进 cpu_ce**，所以停机期间写一个 CSR
> 只动那一个寄存器，mpc / alu_res / data_temp 一概不动
> —— 后面 [102] 的 RESET 之后程序照跑就是这条的兜底。

### 原第 627–631 行

> V. 调试控制台（P3.5）：CPU 写 CSR 15 -> DM 捞走 -> 0x04 CON 取回
> 流程：HALT（BURST_W 要求停机）-> 下载测试程序 -> 先发一条 CON 让 DM 知道
> "主机在看着"（否则没人轮询时 ready 恒 1、字符会被丢）-> RESET -> 逐字符取。

