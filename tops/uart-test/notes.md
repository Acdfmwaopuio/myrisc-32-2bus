# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `tops/uart-test/Makefile`

### 原第 1–22 行

> Tang Nano 20K —— legacy/uart 上板验证外壳
>
> cd tops/uart-test && make          综合+布局布线+打包 (产物默认在 /tmp)
> cd tops/uart-test && make build_save=1    同上, 但产物落 build/ 留档
> make just_run                      下载到 SRAM（掉电即失）
> make flash                         烧到 Flash（掉电保留）
> make sim                           仿真自查外壳(不需要板子) -> PASS/FAIL
> make check                         iverilog 语法/连接检查
> make test                          用 host_test.py 走串口测试
> make extra_flags="-D CLK_13M5"     按 13.5 MHz 算波特率
>
> 为什么本文件自带规则、而不 include 根 Makefile
> 根 Makefile 是 board_srcs = $(rtl_srcs) $(top_src), 而 rtl_srcs 里没有
> legacy/uart/。rtl_srcs 又是无条件赋值; 更麻烦的是
> $(synth_file): $(board_srcs) $(prog)
> 这个依赖列表在**解析时**就展开了, 所以在 include 之后覆盖 board_srcs 只会
> 改到配方里的那一份、改不到依赖, 会留下"改了 uart-tx.v 却不重建"的坑。
> 与其在共享 Makefile 上开后门, 不如本目录自带规则, 边界清楚。
>
> 本设计只有两个源文件、且不例化 CPU, 所以根 Makefile 的 prog/main.hex
> 那一套也用不上。

## `tops/uart-test/board_sim.v`

### 原第 2–22 行

> board_sim.v -- uart_test_top (上板外壳) 的仿真自查
>
> 给上板外壳配一个"主机模型": 一个独立的 UART 发送器 + 接收器, 分别接到 DUT 的
> uart_rx / uart_tx, 位周期与外壳一致。于是不必上板就能验证:
>
> A. banner  —— 外壳的字符表、位序、波特率、TX 通路
> B. 回显    —— 收一字节 -> 原样回显的全环路, 含 RX 通路与总线定序器
>
> 这样在 make just_run 之前就能排掉外壳自身的逻辑错误, 上板只暴露真实的
> 电气/接线/波特率偏差问题。
>
> 依赖: uart_test_top.v + legacy/uart/uart-tx.v + legacy/uart/uart-rx.v
>
> 编译运行 (在 tops/uart-test 目录, 或 make sim):
> iverilog -o /tmp/board_sim.vvp board_sim.v uart_test_top.v \
> ../../legacy/uart/uart-tx.v ../../legacy/uart/uart-rx.v && vvp /tmp/board_sim.vvp
>
> 注意: Verilog-2001 没有 `\r` 转义符, 字符串里写 "\r" 只会得到字母 r。
> 所以 banner 的期望值用拼接 {..., 8'h0D, 8'h0A} 构造, 不要用转义。

## `tops/uart-test/host_test.py`

### 原第 268–276 行

> E —— 两字节最小间隔
> 为什么是"字节与字节的间隔"而不是"回显之后的间隔":
> 如果等回显到了再发, 主机的往返延迟(USB 至少几百 us, latency timer 没调的话
> 16 ms)本来就远大于板上的重新武装窗口 —— 那样量出来的永远是"没问题", 测不到
> 东西。真正要压的是"上一帧的停止位刚结束, 下一帧的起始位能多快跟上", 所以这里
> 写完第一个字节不等回显, 隔 d 微秒直接写第二个。
> 115200 下 1 个位时间 = 8.67 us, 1 个字节 = 10 位 = 86.7 us。

## `tops/uart-test/uart_test_top.v`

### 原第 1–36 行

> Tang Nano 20K 板级顶层 —— legacy/uart (uart_tx / uart_rx) 上板验证外壳
>
> 为什么需要这个外壳
> legacy/uart/uart-tx.v 与 uart-rx.v 都是挂在握手总线上的从机, 而板上没有
> CPU 去驱动它们。这个顶层用一个极小的总线定序器代替 CPU, 做两件事:
>
> 1. 上电后发一行 banner                       -> 验证 TX 通路 + 波特率
> 2. 武装 RX -> 收一字节 -> 原样回显, 然后循环  -> 验证 RX 通路 + RX->TX 全环路
>
> 所以上板后: 先应看到 "MyRISC-32 UART OK", 然后往串口发一个字节就应原样收到。
>
> 重要: legacy/uart 的 RX 目前是"单次触发"—— 每收一个字节都要重写 addr1=1
> 重新武装。本外壳的节奏正好是"武装 -> 收一个 -> 回显一个 -> 再武装", 所以
> 能跑通, 但主机必须"发一个等一个", 不能连发 (连发的第二个字节会被丢弃)。
> 这与 host_test.py 的实现一致。
>
> 引脚 (Tang Nano 20K)
> clk       pin 4    27 MHz 晶振
> rst       pin 88   按键, 按下为高 (板上有下拉)。88 是官方例程验证过的脚;
> 最初用 87, 上板后被反复复位, 见 uart_test.cst
> uart_rx   pin 70   调试器 -> FPGA
> uart_tx   pin 69   FPGA -> 调试器
> led0_n    pin 15   心跳, 约 1.25 s 一个周期 (证明时钟在跑)
> led1_n    pin 16   直接显示 rst 脚电平 (诊断: 正常常灭, 在闪就是引脚不稳)
> led2_n    pin 17   每收/回显一个字节翻转一次
> 三个 LED 都是低电平点亮
>
> 用法
> cd tops/uart-test && make && make just_run
> python3 host_test.py --port /dev/ttyUSB1       (见同目录 host_test.py)
>
> 要按 13.5 MHz 算波特率: make extra_flags="-D CLK_13M5"
> 要自定义分频值:         make extra_flags="-D RELOAD_OVERRIDE=233"

### 原第 49–53 行

> 波特率: legacy/uart 的位周期 = reload + 1 个 clk
> 27   MHz / 234 = 115384.6 baud  (+0.16%)
> 13.5 MHz / 117 = 115384.6 baud  (+0.16%)

### 原第 62–72 行

> 复位
>
> rst 按键 (高有效) 先过约 37 ms 去抖, 再和上电计数器或起来。
> 去抖是必要的: 引脚上任何高频干扰都累计不出有效电平, 因此"引脚抖动 ->
> 反复复位 -> 反复发 banner"这条路径被彻底切断。LED1 直接显示原始 rst
> 电平, 上板时肉眼就能判断这个脚到底稳不稳。
>
> (最初 rst 接的是 pin 87, 上板后观察到外壳被反复复位; 官方已在板上跑通
> 的 cst 用的是 pin 88, 见 uart_test.cst 里的说明。)

### 原第 165–170 行

> 总线定序器: 等 ready -> 拉 valid -> 等 done -> 记数据 -> 撤 valid
>
> legacy/uart 的每个事务都会自己完成, 包括 RX 的武装事务 —— 它要等到收完
> 一整帧才 done。这正好被当作"等一个字节"的原语, 不需要任何轮询。

### 原第 202–205 行

> 协议定序器: 每个状态发起一次总线事务
> !p_wait 时设置本次事务并抬起 issue; p_wait 时等 x_done 再迁移

### 原第 270–275 行

> 状态 LED (低电平点亮)
> led0 = 心跳          -> 时钟在跑
> led1 = 原始 rst 电平 -> 诊断用: 正常应常灭; 若在闪说明复位脚不稳
> led2 = rx_tog        -> 每收/回显一个字节翻转

