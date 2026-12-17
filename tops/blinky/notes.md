# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `tops/blinky/Makefile`

### 原第 1–17 行

> Tang Nano 20K blinky 板级构建（只引出一个 GPIO）
>
> cd tops/blinky && make      综合+布局布线+打包 (产物默认在 /tmp)
> make build_save=1           产物落到 build/ 留档（要烧写/复用比特流时用）
> make just_run               下载到 SRAM（掉电即失）
> make flash                  烧到 Flash（掉电保留）
> make check                  iverilog 语法/连接检查
> make extra_flags="-D USE_USART -D USE_MULDIV"   带上 usart 与乘除法
>
> 程序镜像：prog 指定的 hex 会在综合前拷到 /tmp/main.hex
> （wide_ram.v 用 $readmemh("/tmp/main_words.hex") 初始化片上存储器，需 -D RAM_INIT）
> 默认用 gpio_blink.s 汇编出来的 gpio_blink.hex；
> 想换程序：make prog=../../data/ram_init.hex
>
> 源文件清单、工具链与 Gowin 规则都在仓库根 Makefile 里，
> 本文件只描述板级差异（顶层、约束、程序镜像）。
> 相对路径以「执行 make 的目录」为基准，故须在本目录内执行。

## `tops/blinky/gpio_blink.s`

### 原第 1–25 行

> GPIO 点灯测试 —— 对应 gpio_reg.v 里的 8 位准双向 GPIO
> 寄存器 0xFFFF_F800（+0x00 ODR 写 / +0x04 IDR 读），8 根引脚是
> pin 79/86/49/55/48/51/54/56；而 pico_dbg_top.v 把 **ODR[3:0] 镜像到
> led[3:0] = pin 15..18**（板载 LED，**低电平点亮**）。
>
> ⚠ 本程序只写 ODR 的 bit0（sw 1 / sw 0），所以实际现象是
> **LED0 在闪，LED1..3 常亮**（ODR[3:1]=0 是"强拉低"= 点亮），
> 并不是"单颗 LED 闪"。想要单颗流动得写 0x0E/0x0D/0x0B/0x07 这种值
> —— 见 tops/dbg/prog/led_flow.s。
>
> 新内存图（doc/dma-design.md §3）：MMIO 在 0xFFFF_8000-0xFFFF_FFFF，
> 从 r0 出发的 16 位符号扩展偏移 -0x800 正好够到，**不再需要 lui/addi 造基址**。
>
> 注意 1：汇编器里 sw 是 `sw <基址rs1>, <数据rs2>, imm`
> （doc/assembly_syntax.md 里写的 `sw rs2, rs1, imm` 是反的）
> 注意 2：延时用内联循环，不调子程序。
> 曾经的理由是"2F-jal / 20-jalr 的写回用了未定义宏 `abus_sel_dtmp`，
> 返回地址恒为 0" —— **那个 bug 早已修掉**。回归测试见 tbs/jal-tb.v
> （`make jal-tb`）：`jal rd, r0, off` 会正确写回 pc+4；真的拿 jal/jalr
> 做子程序调用的例子见 tops/dbg/prog/blink_half.s。
> 这里保持内联只是因为更短，**不是**因为 jal 不能用。
>
> 汇编：
> tools/assembler/bin/myrisc32-none-abi-as -i tops/blinky/gpio_blink.s \
> -o /tmp/gpio_blink.hex -f hex

## `tops/blinky/pico_top.v`

### 原第 1–11 行

> Tang Nano 20K 板级顶层 —— 引出 8 位准双向 GPIO
>
> clk     : pin 4 （系统时钟，与 myrisc32_pico/tops/clkstep.cst 一致）
> rst     : pin 87（按键，高有效）
> gpio[7:0]: 8 位准双向口，引脚见 pico.cst（CPU 写 0xFFFF_F800 的 ODR，
> 读 0xFFFF_F804 的 IDR；写 0 = 强拉低，写 1 = 释放 + 弱上拉）
> mclk    : pin 16（送给 CPU 的时钟测试点）
>
> 程序镜像由 wide_ram 的 $readmemh("/tmp/main_words.hex") 在综合时载入
> （定义 RAM_INIT 时生效），顶层 Makefile 会在综合前把 prog 指定的 hex
> 拷到 /tmp/main.hex，再用 tools/hex2words.py 转成字级 hex。

