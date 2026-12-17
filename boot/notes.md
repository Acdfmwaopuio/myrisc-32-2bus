# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `boot/bootloader.c`

### 原第 1–53 行

> bootloader.c -- 上电从 TF 卡把 MAIN.EXE 搬进 0x4000 然后跳过去
>
> bash boot/mkboot.sh                                     # -> boot/build/bootloader.hex
> python3 tops/dbg/dbg_host.py --port /dev/ttyUSB2 \
> --prog boot/bootloader.c --no-run --no-verify       # 开发期：下载就跑
>
> 它干的活（每一步失败都会打串口 + LED 闪码，然后**重试**）
> 1. 软 SPI 初始化 SD 卡            （devices/sd-spi/sd_spi.h）
> 2. 找卷 + 解析 BPB（挂载 FAT32）  （devices/sd-spi/fat32.h）
> 3. 在根目录里找 MAIN.EXE
> 4. 检查大小（0 < size <= 32KB）
> 5. 逐块读出来，拷到 0x4000
> 6. 跳 0x4000
>
> 载荷的约定（详见 boot/README.md）
> 裸二进制、加载地址 = 入口 = 0x4000、长度 = 文件大小。
> 所以搬运这一步没有头部要解析 —— 从第 0 字节铺到第 size-1 字节就完事。
>
> LED 怎么用
> `pico_dbg_top.v:132` 是 `assign led = gpio_odr[3:0]` —— 板载 LED0..LED3
> 镜像的是 **P0** 的 ODR 低 4 位（低电平点亮）。
>
> ⚠ 以前写这里有陷阱：软 SPI 当时挂在 **P0** 上，MISO/MOSI/SCK/CS 正好是
> P0 的 gpio[2..5]，也就是 **LED2 就是 MISO、LED3 就是 MOSI**，动
> gpio_odr[3:2] 等于把 SPI 两根线按在地上，所以只能碰低两位。
> 现在 SPI 搬到 **P1**（板载卡槽）了，P0 上没有任何 SPI 线，这个冲突
> 不存在了 —— 但 `leds()` 还是只碰低两位，因为两颗灯够用了。
>
> ⚠⚠ **别再用 `sospi_odr` 当 LED 的影子**：那个影子现在存的是 **P1** 的
> 电平，拿它去 commit 会把 SCK/MOSI 按死。LED 直接写 P0 的 ODR
> （见下面 `GPIO0_ODR`）。
>
> LED0 = 状态码，闪 n 下停一会儿，然后重试：
> 1 下  SD 卡没起来（查线 / 上拉 / 供电 / 卡插没插）
> 2 下  卡起来了但不是能认的 FAT32
> 3 下  根目录里没有 MAIN.EXE
> 4 下  文件大小不对（0 或 > 32KB）
> 5 下  读文件中途断了
> LED1 = 进度：拷贝时每读一块翻一次。
> 两颗一起快闪 3 下 = 成功，紧接着跳走。
>
> 内存图（为什么是 0x4000）
> 0x0000-0x3FFF  block0 16K   bootloader 自己的代码 + 载荷的栈（向下长）
> 0x4000-0xBFFF  data1-4 32K  **载荷**（= MAIN.EXE 的目标窗口；2026-10-17
> data1-4 由 4K 加深到 8K，窗口从 16K 扩到 32K）
> 0xC000 以上    未译码空洞（北桥静默成功，读写不报错也不保存）
> 所以载荷必须 <= 32KB，超了尾部就落进空洞 —— 那种 bug 运行期完全没症状。

### 原第 55–68 行

> 卡的后端：编译期二选一。
>
> 默认                SPI 模式（soft_spi.h + sd_spi.h）
> -D BOOT_SD_NATIVE   SD **原生模式 4-bit**（sd_native.h）
>
> 两个后端的接口是**刻意对齐**的（sd_init / sd_read_block / sd_ccs / sd_t_*），
> 所以下面的搬运逻辑一行都不用分叉 —— 只有这一处 #include 不同。这也是当初
> 把 sd_spi.h 和 sd_native.h 做成同一组接口名（而不是各起一套）的全部意义。
>
> ⚠ 用原生模式时卡必须**刚拔插过**：SPI 模式是单向门，见 sd_native.h 顶部。
>
> 引脚：两者都是板载卡槽 J7、都挂 GPIO 第二口 P1，映射是 sd_pins.h 的单一
> 真相（本文件不再自己 #define 一套 —— 旧版在这里写死过 P0 的 2/3/4/5，
> SPI 搬家到 P1 之后就成了错的）。sd_native.h 自己会带 sd_pins.h。

### 原第 77–80 行

> 两个"瘦身开关"：头文件里的 static 函数没有死代码消除（cproc 会把没调用到
> 的也发出来），所以用不到的部分必须显式关掉，否则白占 block0 的空间。
> FAT32_NO_ROOTLIST  fat32.h 的根目录遍历（诊断用，这里用不到）
> UART_NO_RX         uart.h 的接收侧（bootloader 只发不收）

### 原第 116–123 行

> LED：板载 LED0..LED3 = **P0** 的 ODR 低 4 位（低电平点亮）
>
> ⚠ 一定要写 P0 的 ODR（0xFFFF_F800），**不是** soft_spi 的 `sospi_odr` ——
> 那个影子现在存的是 P1（SPI 四根线）的电平，拿它 commit 会把 SCK/MOSI 按死。
>
> 高 4 位一律写 1（释放）：P0[1:0] 是定时器的计数输入脚，别顺手把它们拽低。

## `boot/main.c`

### 原第 1–37 行

> main.c -- bootloader 的示例载荷：4 颗板载 LED 流水
>
> boot/mkexe.sh            # -> boot/build/main.exe（裸二进制，156 字节）
>
> 它同时是"载荷规范"的活样板（规范细节见 boot/README.md）：
>
> 1. **链接到 0x4000、入口也在 0x4000**（= 镜像第一个字节）。
> crt0（qbe 后端插进来的那段）把 sp 设成 0x4000，栈**向下**长进
> block0 的 0x2000-0x3FFF —— 所以载荷自己绝不能去用 block0，
> 那里是 bootloader 和栈的地盘。
>
> 2. **整份载荷必须落在 0x4000-0xBFFF**（data1-4，各 8K，共 32KB；
> 2026-10-17 由 16KB 加深）。超出 0xC000 就是未译码空洞，而北桥对
> 空洞是"静默成功"（done=ready=1）—— 读写不报错、只是全部丢失，
> 症状是"能跑，但一访问大数组就算错"。mkexe.sh 会拦这个。
>
> 3. **不能出现 `*` `/` `%`**：默认比特流把乘除单元裁掉了
> （alu.v:62 的 `ifdef USE_MULDIV`），用了就是运行期跑飞。
>
> 现象（和 tops/dbg/prog/led_flow_c.c 完全一样，只是那份链在 0x0）
> CPU `sw` 到 0xFFFF_F800 -> gpio_reg.odr[3:0]
> pico_dbg_top.v `assign led = gpio_odr[3:0]` -> pin 15/16/17/18（LED0..LED3）
> 板载 LED **低电平点亮**，所以"只让第 k 颗亮"就是 ODR[3:0] = 0xF - m，
> m 是 one-hot 的亮灯位（1/2/4/8）。每步 m += m，溢出到 0x10 回到 1。
>
> 只碰 ODR 低 4 位：高 4 位引在 gpio[7:4] = pin 48/51/54/56
> （LCD_DEN 和 MAX98357A 的 I2S），写 0 让它们安静。
>
> 节奏
> 两级空转循环。延时数值的**标定过程**写在 tops/dbg/prog/led_flow_c.c 的
> 头部（仿真测斜率：内层 57 拍/次、外层固定 182 拍，27MHz 下 ≈0.207 秒/颗）。
> 这里不重复那份推导 —— 那支程序本来就是这套节奏的标定台。
> 想改快慢就改 DLY_OUTER：14 -> 0.207 秒/颗，7 -> 0.104 秒/颗。

## `boot/mkboot.sh`

### 原第 2–16 行

> mkboot.sh -- 把 boot/bootloader.c 编成能下载/能烧进 ROM 的镜像
>
> bash boot/mkboot.sh                 # -> boot/build/bootloader.hex
> bash boot/mkboot.sh foo.c out.hex   # 换源文件 / 换产物
>
> 产物是**逐字节的 $readmemh hex**，给两个用途：
> 1. 开发期：`python3 tops/dbg/dbg_host.py --prog boot/build/bootloader.hex`
> 或者直接 `--prog boot/bootloader.c`（dbg_host 自己会走这条工具链）；
> 2. 出厂：把这份 hex 换成 `data/ram_init.hex` 再重出比特流，就变成上电
> 直接跑的 bootloader —— 那一步要人来做（涉及综合，见 AGENTS.md §1）。
>
> 为什么不是 `-f bin`：0x0000 起步的镜像要烧进 ROM/下载器，而两者的入口都是
> top/dbg 的 `$readmemh`。载荷（main.exe）反过来要裸二进制，那是 mkexe.sh 的事。

### 原第 38–42 行

> MKBOOT_DEFS 用来加编译期开关，眼下主要一条是 `-D UART_NO_TX` ——
> 板上比特流没带 `-D USE_USART` 时 uart_dev 整块不在设计里，uart_putc 会死在
> "等 tx_ready"（STAT 恒 0）上，这时得编一份哑串口的镜像。
> 见 devices/std-uart/uart.h 顶部与 boot/README.md。
> shellcheck disable=SC2086

### 原第 49–52 行

> crt0（设栈顶 + 跳 main）是一份**普通汇编**，当第一个输入传进去。
> ⚠ 排第一：复位向量硬连线到 0，段基址按命令行顺序分配。
> dbg_con.s 排最后：它只提供调试控制台（P3.5）的 dbg_putc；谁 include
> devices/dbg-con/dbg_con.h 谁就用得上，不调用也只是多几十字节。

## `boot/mkexe.sh`

### 原第 2–29 行

> mkexe.sh -- 把一个 C 程序编成 bootloader 能搬的载荷（main.exe）
>
> boot/mkexe.sh                       # 默认编 boot/main.c -> boot/build/main.exe
> boot/mkexe.sh foo.c                 # 换源文件，产物还是 boot/build/main.exe
> boot/mkexe.sh foo.c /tmp/bar.exe    # 换源文件也换产物路径
>
> main.exe 的约定（和 boot/bootloader.c 那边是一份契约，改这里必须同步
> boot/README.md 和 bootloader.c 的 BOOT_FILE/PAYLOAD_ADDR/PAYLOAD_MAX）
> * **裸二进制**：文件第 0 个字节 = 加载地址上的第 0 个字节。
> * 加载地址 = 0x4000，入口 = 0x4000（= 镜像第一个字节，那儿是 crt0 的 _start）。
> * 长度 = **文件大小**。bootloader 不用去解析头部，FAT 目录项里就有。
> * **可以用 `*` `/` `%`**（2026-10-17 澄清）：板级镜像是 `tops/dbg` 的
> `make full`，它强制带 `-D USE_MULDIV`，乘除单元在比特流里。见文件末尾。
>
> 为什么用 `ld --text-base 0x4000` 而不是在源码里写 `.org 0x4000`
> `--text-base` 是链接期的事：段基址、符号地址、**重定位回填**全按 0x4000 算。
> `.org` 只是挪段内游标 —— crt0 里 `lui ra, main` 那种绝对地址会算错。
>
> ⚠ `ld` 默认会拦"入口不在 0"（硬件复位向量硬连线到 0，rtl-design/pcptr.v:35），
> 这是给上电镜像用的规矩。载荷本来就该在别处，所以显式加 `--payload` 放行。
>
> 为什么先 `as -c` 再 `ld`，而不是 `as` 一步到位
> `as` 没有 `--text-base`（它内部链接时 base 全 0），只有独立的 `ld` 有。

### 原第 81–93 行

> 乘除法：**只提示，不拦截**（2026-10-17 改）
> 老版这里硬失败，依据是"默认比特流把乘除单元裁掉了（alu.v:62 的 ifdef）"。
> 那句话在 `make full` 带上 `-D USE_MULDIV`（tops/dbg/Makefile:128）之后就不成立
> 了：板级镜像有乘除单元，而载荷只可能通过同一个比特流里的 bootloader 加载。
> 它拦的恰好是任何带数组下标 `a[i]`、带 `*` `/` `%` 的正常 C 代码 —— 管得太宽。
>
> alu.v 的 ifdef 没变，仍然存在"裁掉乘除又要跑载荷"的镜像组合（比如根 Makefile
> 的 `make bit`，它不带 USE_MULDIV）。那种组合下用了乘除法确实会跑飞，但
> **哪个镜像配哪份载荷是人的判断**，脚本不做这个假设。
>
> 想让它重新当错误就自己加回去；这里只把事实打出来，省得下次又有人以为
> "不能用乘法"。

## `boot/smoke.sh`

### 原第 2–31 行

> smoke.sh -- 不上 bootloader，直接把载荷跑到 0x4000 上验证
>
> bash boot/smoke.sh                     # 用 boot/build/main.exe
> bash boot/smoke.sh /tmp/foo.exe        # 换一个载荷
>
> 干什么
> 编一个"两步走"的镜像：
> .org 0x0000   跳板：lui r1, 0x4 / jalr zero, r1, 0   —— 硬件复位向量在 0，
> 这两条把 PC 送到 0x4000
> .org 0x4000   载荷原样铺开（main.exe 的字节）
> 然后交给 tops/dbg/dbg_host.py 下载。对 CPU 来说这和"bootloader 已经搬完、
> 跳过去了"完全等价 —— 差别只是这次的搬运工是下载器，不是你的 bootloader。
>
> 为什么需要它
> 载荷自己没法单独跑：硬件复位向量硬连线到 0（rtl-design/pcptr.v:35），
> 而下载器只能写 RAM、不能设 PC。所以在 bootloader 写出来之前，这是唯一能
> 验证"链到 0x4000 的载荷真的能跑"的办法。bootloader 出来后它就是对照组：
> 两边现象不一样，问题一定在搬运/入口，不在载荷本身。
>
> 产物
> boot/build/smoke.hex    逐字节的 $readmemh（0x0 跳板 + 0x4000 载荷，中间是空洞）
>
> ⚠ hex 是稀疏的（中间 0x4000 那段不写），但下载器按地址范围传，所以
> 0x0000-0x7FFF 这 32KB RAM 会被完整覆盖一遍 —— 这是有意的：
> 空的地方填 0，载荷拿到的初始内存和 bootloader 场景一致。

### 原第 50–54 行

> 跳板 + 载荷。
>
> 跳板用 lui+jalr 而不是 `jal @0x4000`：后者是 PC 相对的，得靠汇编器算，
> 而这里要的就是一个**绝对**的 0x4000（lui 的语义是 uimm20 << 12，
> 所以 0x4000 要写成 0x4）。

