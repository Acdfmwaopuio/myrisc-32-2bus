# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `devices/sd-spi/fat32.h`

### 原第 1–35 行

> fat32.h -- FAT32 **只读**：挂载 + 按短名找文件 + 跟簇链顺序读
>
> #include "../soft-spi/soft_spi.h"
> #include "sd_spi.h"        // 提供 sd_read_block()
> #include "fat32.h"
>
> if (!fat32_mount()) ...
> if (!fat32_open("MAIN.EXE")) ...
> while ((n = fat32_read(buf, sizeof buf)) > 0) ...
>
> 只做三件事，别的都不做
> 挂载（找卷 + 解析 BPB）、在**根目录**里按 8.3 短名找一个文件、跟着簇链
> 把它从头读到尾。没有写、没有子目录、没有 LFN、没有碎片整理、没有长文件名。
> 够 bootloader 用了 —— 这也是"不要 FatFs"的理由：整份 FatFs 有 6800 行，
> 而 block0 只有 16KB，光放代码就放不下。
>
> 怎么做到能脱离硬件单测
> 本文件**只依赖一个原语**：
>
> int sd_read_block(unsigned int blk, unsigned char *buf)
>
> 它在 sd_spi.h 里（真机），也可以在宿主机测试里换成"从镜像文件读"
> （见 test_fat32_host.c）。所以 BPB 偏移、簇号换算、目录项匹配这些最容易
> 写错的地方，可以拿一张真卡的镜像在 PC 上一次跑完，不用上板。
>
> ⚠ 只有一个扇区缓冲 fs_sec
> RAM 金贵，所以数据扇区和 FAT 扇区共用 fs_sec。**fat32_next() 会覆盖
> fs_sec** —— 只能在一段数据扇区已经用完（拷出去/打完）之后调。
> fat32_read() 和 fat32_find_root() 里的时序都是按这个前提排的，
> 改它们的时候务必保持。

### 原第 56–61 行

> 状态：几何 + 打开的文件。
>
> 用全局而不是结构体，和 soft_spi.h / uart.h 一个风格：C 工具链一次只编一个
> 源文件，单 TU 里静态全局最省事，也没有 accessor 的调用开销。

### 原第 134–145 行

> 挂载
>
> 卷在哪，三种可能（按顺序试）：
> 1. LBA 0 本身就是 VBR —— 整卡一个文件系统，没有分区表；
> 2. LBA 0 是 MBR，四个分区项里挑一个 FAT 类型的（0x0B/0x0C/0x06/0x0E）；
> 3. 分区表是**空的**（本仓库那张卡就是：0x55AA 在，四项全 0），
> 那就退回 2048 —— 这是实际烧录工具留下的样子。
>
> ⚠ 第 3 条不是"兜底一下图省事"：那张卡的 MBR 确实是空的，只写死 0 或只写死
> 2048 都会在换一张卡的那天翻车，所以三条都留着。

### 原第 218–222 行

> FAT 表：第 clu 簇的下一簇
>
> ⚠ **会覆盖 fs_sec**，只能在一段数据扇区用完后再调（见文件头）。

### 原第 236–240 行

> "MAIN.EXE" -> 目录项里的 11 字节（空格填充、全大写）
>
> 目录项里名字是定长的，不转就得让调用者自己数空格，太容易错。

### 原第 338–355 行

> 根目录遍历（诊断/将来做启动菜单用）
>
> fat32_root_reset();
> while (fat32_root_next(&e)) { ... 看 e[0..31] ... }
>
> 返回的是**原始 32 字节目录项**，LFN 项也会给出来（调用方自己按 attr 过滤）——
> 排查"文件明明在卡上，为什么找不到"时，能看到 LFN 项本身很有用。
> e 指向 fs_sec，**下次调用就失效**。
>
> ⚠ 和 fat32_next() 一样受"只有一个扇区缓冲"的约束：遍历中别去调
> fat32_read()/fat32_open()，它们会把 fs_sec 抢走。
>
> ⚠ 定义 FAT32_NO_ROOTLIST 可以**整块去掉**它。这不是洁癖：头文件里的
> static 函数**没有死代码消除** —— cproc 会把没调用到的函数也发出来，
> 于是这一小段（遍历 + 名字格式化）无论谁 include 都要付 1.3KB 的代价。
> bootloader 在 16KB 的 block0 里，付不起。

## `devices/sd-spi/fat_read.c`

### 原第 1–27 行

> fat_read.c -- 从 TF 卡的 FAT32 里读一个文件打到串口
>
> python3 tops/dbg/dbg_host.py --port /dev/ttyUSB2 \
> --prog devices/sd-spi/fat_read.c --no-run --no-verify
> 用户串口 /dev/ttyUSB0 @115200（CH340），调试口 /dev/ttyUSB2（SIPEED if01）
>
> 现在它只是一层"壳"：真正的活都在两个库里
> devices/soft-spi/soft_spi.h  软件 SPI 主机（GPIO 位翻转）
> devices/sd-spi/sd_spi.h      SD 卡 SPI 模式：命令帧、读块
> devices/sd-spi/fat32.h       FAT32 只读：挂载、找文件、跟簇链读
> devices/std-uart/uart.h      串口
>
> 之前这些全挤在这一个文件里（460 行），于是 bootloader 想复用就只能再抄一遍。
> 拆开之后 bootloader 直接用同一份 sd_spi.h + fat32.h，这个程序退化成
> "把库里发生的事打出来" —— 它的价值变成了**诊断台**：
> 卡/接线/BPB 有任何异常，先跑它，每一步的原始值都在下面。
>
> 顺带，fat32.h 是可以脱离硬件单测的（它只依赖 sd_read_block 一个原语）：
> bash devices/sd-spi/test_fat32.sh
>
> 接线：板载 TF 卡槽 -> GPIO P1（完整映射见 sd_pins.h）
> P1[0]=pin83=SCK  P1[1]=pin82=MOSI  P1[2]=pin84=MISO  P1[3]=pin81=CS
> ⚠ SCK 必须上拉（准双向口写 1 = 高阻；卡槽 CLK 板上没有上拉，dbg.cst 里
> gpio1[0] 已 PULL_MODE=UP，其余几根靠板上 10K）

### 原第 108–111 行

> 列一遍根目录
> 这一步不是装饰：**"文件明明拷进卡里了，为什么找不到"** 十次有九次
> 是短名不对（比如卡上叫 MAIN.EXE 而程序找的是 MAIN.BIN，或者工具
> 写成了长文件名 MAIN.EXE.TXT）。把目录项原样打出来，一眼就能看出来。

## `devices/sd-spi/mk_testimg.py`

### 原第 183–186 行

> FAT
> ⚠ 只写**用到的**那几个表项，不要 materialize 整张 FAT：一张
> 3749 扇区的 FAT 是 1.9MB，两份就是 3.8MB，而实际用到的簇不到
> 十个。镜像落在 tmpfs 上，白写就是白占 RAM。

## `devices/sd-spi/pin_walk.c`

### 原第 1–20 行

> pin_walk.c -- 慢速"引脚走访"：把 4 根 SPI 脚轮流高/低翻转，串口报号
>
> 用途：**用万用表在卡那边认线**。
> 程序把 4 根脚一根一根地以 ~0.7Hz 翻 4 次（每根约 6 秒），
> 同时往用户串口打印"现在翻的是哪一根"。
> 你把表笔点在卡的某个触点上，看它跟着哪一段报号跳 —— 就认出来了。
>
> 建议顺序：
> 1) 卡先别插（或插着也行），表笔放卡槽触点/引出的 SDIO 上，确认 4 根都能跳
> 2) 再把表笔移到卡的触点上，逐个触点试，记下"触点 N 跟着 pin XX 跳"
> 3) 期望结果：
> 触点 2 = DAT3/CS   <- FPGA pin 81 (P1[3])
> 触点 3 = CMD/MOSI  <- FPGA pin 82 (P1[1])
> 触点 5 = CLK       <- FPGA pin 83 (P1[0])
> 触点 7 = DAT0/MISO <- FPGA pin 84 (P1[2])
> （触点编号见 SD 规范；microSD 编号与全尺寸 SD 卡**不同**，别照抄）
>
> 注意：翻转时其余三根都保持在"释放"（= 上拉到高），所以不会打架。

## `devices/sd-spi/sd_diag.c`

### 原第 1–14 行

> sd_diag.c -- 分离实验：MISO 为什么在"发命令"时变 0
>
> sd_min 观察到的怪事：
> [1c]（CS 低，只灌 0xff，不发命令）-> MISO ≈ 0xff
> 发 CMD0                          -> MISO 全 0x00
> 这一版把变量拆开：
> [A] CS 高（卡没被选中）+ 发 CMD0   -> 若还是 0，就不是卡在驱动
> [B] CS 低 + 全速      + 发 CMD0
> [C] CS 低 + dly=200   + 发 CMD0   -> 变好 = 时序问题
> [D] CS 低 + dly=2000  + 发 CMD0
> [E] CS 低 + 全速      + 不发命令，只灌 0xff
> [F] CS 低 + 全速      + 只发一个字节 0x40

## `devices/sd-spi/sd_min.c`

### 原第 1–13 行

> sd_min.c -- 软 SPI 探 TF 卡（精简版）
>
> 大探针 sd_probe.c 堆到 14KB（离 block0 的 16KB 只剩 2.3KB 栈）后行为异常，
> 这一版**只留必需的**：初始化 -> CMD0 -> CMD8 -> ACMD41 -> CMD58 ->
> CMD17 读两个扇区。没有自检、没有回环、没有降速扫描。
>
> 接线：TF 卡在**板载卡槽**、接 GPIO 第二口 P1（完整映射见 sd_pins.h）：
> P1[0] = pin 83 = SCK    -> 卡 CLK  (SDIO_CLK) ★dbg.cst 里 PULL_MODE=UP
> P1[1] = pin 82 = MOSI   -> 卡 CMD  (SDIO_CMD)
> P1[2] = pin 84 = MISO   <- 卡 DAT0 (SDIO_D0)
> P1[3] = pin 81 = CS     -> 卡 DAT3 (SDIO_D3)

## `devices/sd-spi/sd_pins.h`

### 原第 1–34 行

> sd_pins.h -- 板载 TF 卡槽的软 SPI 引脚/寄存器映射（**单一真相**）
>
> 在 #include "../soft-spi/soft_spi.h" **之前** #include 本文件。
> （soft_spi.h 里那些配置项都是 #ifndef，所以这里先定义就生效。）
>
> 硬件
> TF 卡走**板载卡槽 J7**，挂在 GPIO 的第二口 P1 上（不是 P0 排针那套了）。
> P1 是同一个 GPIO 设备（设备 7）的第二口：
> P1 ODR = 0xFFFF_F808（偏移 -0x7F8）
> P1 IDR = 0xFFFF_F80C（偏移 -0x7F4）
> 北桥把整个 0xFFFF_F800 槽都译给设备 7，所以这两个地址不用改北桥
> （见 rtl-design/soc_v2.v 与 devices/gpio_reg.v）。
>
> 位序（由 tops/dbg/dbg.cst 的 gpio1[..] 约束固定）：
> P1[0] = pin 83 = SDIO_CLK -> SCK
> P1[1] = pin 82 = SDIO_CMD -> MOSI
> P1[2] = pin 84 = SDIO_D0  -> MISO
> P1[3] = pin 81 = SDIO_D3  -> CS
> P1[4] = pin 85 = SDIO_D1  （SPI 模式不用，保持释放）
> P1[5] = pin 80 = SDIO_D2  （SPI 模式不用，保持释放）
> P1[6] = pin 30 / P1[7] = pin 31（引到排针，本库不碰）
> 即 P1[3:0] 正好是一整套 SPI，P1[5:4] 是 D1/D2。
>
> 电气（和之前外接模块那套的关键差别）
> 板载卡槽的 CMD/D0/D1/D2/D3 板上各有一个 10K 上拉（R55/R56/R57/R53/R54），
> 只有 **CLK 没有上拉**（只串了一个 22R 的 R49）。本 SoC 的 GPIO 又是准双向口
> "写 1 = 释放（高阻）"，所以：
> ★ dbg.cst 里 gpio1[0]（SCK）必须 PULL_MODE=UP，否则时钟抬不起来；
> 其余几根靠板上 10K，dbg.cst 里是 PULL_MODE=NONE。
> D1/D2 靠 SOSPI_EXTRA_HIGH 保持"释放"，由板上 10K 拉到高。

### 原第 53–65 行

> SD **原生模式**（1-bit / 4-bit）的角色名 —— 同一组引脚，换一种叫法。
> 驱动在 devices/sd-native/sd_native.h。
>
> ⚠ SPI 模式和原生模式的角色是**交叉**的，抄串了就是"看起来在跑但读不到"：
> SPI 的 CS   <- 原生模式的 DAT3
> SPI 的 MISO <- 原生模式的 DAT0
> SPI 的 MOSI -> 原生模式的 CMD
> 所以两边各留一套名字、不互相 #define，就是防手滑。
>
> 原生模式（尤其 4-bit）需要**全部六根**，这是它和 SPI 的另一个区别：
> SPI 只用四根，D1/D2 挂着不用；4-bit 读的时候四条 DAT 都是输入。

## `devices/sd-spi/sd_probe.c`

### 原第 1–25 行

> sd_probe.c -- 软件 SPI 探 TF 卡（SPI 模式），用户串口输出
>
> 接线：TF 卡在**板载卡槽**、接 GPIO 第二口 P1（完整映射见 sd_pins.h）：
> P1[0] = pin 83 = SCK    -> 卡的 CLK  (SDIO_CLK) ★dbg.cst 里 PULL_MODE=UP
> P1[1] = pin 82 = MOSI   -> 卡的 CMD  (SDIO_CMD)
> P1[2] = pin 84 = MISO   <- 卡的 DAT0 (SDIO_D0)
> P1[3] = pin 81 = CS     -> 卡的 DAT3 (SDIO_D3)
> （卡座上的 DAT1/DAT2 由板上 10K 上拉为高，SPI 模式不用）
>
> ⚠⚠ 上电第一件事看 [1] 行：准双向口写 1 = 高阻，所以 SCK/MOSI/CS
> **必须有上拉**，否则从机看不到高电平。特别是 **SCK** —— SD 规范里
> CLK 由主机推挽驱动，卡内部**不给它上拉**，没有外部上拉就完全跑不了。
>
> 这张测试卡已知信息（从 PC 上 dump 的 BPB 解析出来的）：
> 240 MiB，**SDSC**（< 2GB，所以 SPI 模式下是**字节寻址**，地址 = 扇区*512）
> FAT32，簇 512 字节，卷起始 **LBA 2048**，序列号 1E11-D512
> 根目录里一个 readme.txt = "hello world!"
> ⚠ 卡上现在**没有分区表**（LBA 0 是空 MBR），要看 FAT32 得直接读 LBA 2048
>
> 编译/下载：
> python3 tops/dbg/dbg_host.py --port /dev/ttyUSB1 \
> --prog devices/sd-spi/sd_probe.c --secs 60
> 然后： python3 devices/mpu6050/mpu6050_term.py

### 原第 58–64 行

> SD 卡 SPI 模式协议
>
> 命令帧 = 0x40|cmd, arg[31:24], arg[23:16], arg[15:8], arg[7:0], crc
> CRC 只有 CMD0(0x95) 和 CMD8(0x87) 是必须对的，之后卡的 CRC 校验默认关，
> 其余一律发 0xFF（这是沿用多年的通行做法）。

### 原第 133–139 行

> 把 CMD 线（= MOSI，P1[1]/pin 82）**当输入**采一个字节：
> 释放 MOSI（准双向写 1 = 高阻），然后打 8 个 SCK 并读回 gpio1[1]。
> 用途：CS 如果没接到卡的 DAT3，卡就不进 SPI 模式 —— 但它会在 **CMD** 上
> 按 SD 模式应答。所以"CMD 线上有没有动静"能直接区分：
> 有  -> 卡活着、在 SD 模式 -> **CS 没到卡**
> 没有-> 卡看不到时钟/命令，或没上电
> ⚠ 正常 SPI 模式下 MOSI 是主机独占的，卡不会驱动它，所以这里读到 0xff。

### 原第 213–219 行

> [1d] 交叉检查：依次把**一根**脚强拉低，其余全释放，看别家跟不跟
> 正常：只有被拉低的那根读 0，另外三根都读 1。
> **别的脚跟着掉 = 两根线短路/接成一坨了。**
> ⚠ 卡可能驱动 MISO/CMD，所以 MISO 那一列偶尔为 0 不一定是短，
> 但"其它三列跟着某一行掉"就是实锤。

### 原第 255–260 行

> [1b] 回环自检 —— **一根跳线把 MOSI(P1[1]) 和 MISO(P1[2]) 短接**
> 过了 = FPGA 侧（引脚 + 软件收发时序）完全正常，问题在卡那边
> ⚠ 这是给"外接线"排查用的；板载卡槽上就是把 pin82 和 pin84 短一下，
> 短接前先把卡拔了，免得卡和 MOSI 抢线

### 原第 288–291 行

> [1c] MISO 长观察：CS 低，连灌 256 个字节，看 MISO 有没有动过
> 卡只要活着（不论 SPI 还是 SD 模式）通常总会驱动一下

### 原第 344–347 行

> [3b] CMD0 的**原始**响应字节 —— 看 MISO 到底在不在动
> （全 0xff = MISO 被上拉钉死：要么卡不应答，要么这根没接上）

### 原第 404–407 行

> [3d] 把 CMD 线当输入采 —— 判断"卡在不在 SD 模式"
> 有动静 = 卡活着但在 SD 模式 = **CS 没接到卡的 DAT3**

### 原第 440–452 行

> [3e] CS 高 / CS 低 对两根数据线的影响
>
> 这一条能分开两个一直分不清的可能：
> 卡在响应片选（CS=1 / CS=0 读到不同电平）
> -> CS 是通的、卡在 SPI 模式；那它就该在 DAT0 上应答。既然我们在
> "MISO=pin84" 上读不到，就说明 **MOSI/MISO 接反了** ——
> 我们当成 MOSI 的 pin82 其实是卡的 DAT0，释放后读它读到的
> 就是卡在驱动的电平。
> 卡对片选毫无反应（两种情况一样）
> -> 卡没在响应 CS：要么它还在 SD 模式，要么那两根根本没接到卡上。
> ⚠ 故意**不打时钟**，只动 CS 电平，避免改变卡的状态。

### 原第 653–656 行

> [10] 吞吐实测：连读 16 个扇区（8KB），用周期计数器量
> 这是本方案最关键的一个数 —— 直接决定 16KB 的加载时间

## `devices/sd-spi/sd_spi.h`

### 原第 1–33 行

> sd_spi.h -- SD 卡 SPI 模式：命令帧 + 读块
>
> #include "../soft-spi/soft_spi.h"
> #include "sd_spi.h"
>
> if (!sd_init()) ...                       // CMD0 -> CMD8 -> ACMD41 -> CMD58
> if (!sd_read_block(2048, buf)) ...
>
> 定位
> 这一层只管"把一块 512 字节从卡上搬进内存"，**不认识文件系统**。
> FAT32 在 fat32.h 里，它只依赖下面这个原语：
>
> int sd_read_block(unsigned int blk, unsigned char *buf)
>
> 所以 fat32.h 可以脱离 SPI 单独测 —— 宿主机上给个"从镜像文件读"的假
> sd_read_block 就能把整个 FAT 解析跑一遍（见 test_fat32_host.c）。
>
> **本库不打印任何东西。** 当初这些诊断是直接 uart_puts 在 sd_init 里的，
> 于是库就绑死了 UART、也没法在宿主机上跑。现在改成把过程量放进 sd_t_*
> 全局，调用者想打什么自己打（bootloader 就一个字节都不打，只看 LED）。
>
> 两条踩过的坑（都在这里挡着）
> 1. **CMD 的 CRC7 必须是真算的**，不能图省事发 0xFF。卡会回 R1=0x09
> （COM CRC ERROR），ACMD41 永远出不了 idle，现象是"卡不响应"。
> SPI 模式下只有 CMD0/CMD8 强制查 CRC，但卡实际会查所有命令 —— 别赌。
> 2. **CCS 决定寻址方式**：CMD58 的 OCR 里 bit30 是 CCS。
> CCS=1（SDHC/SDXC，**包括这张 240MB 的小卡**）命令参数就是**块号**；
> CCS=0（SDSC）命令参数是**字节地址 = 块号 * 512**。
> 搞错的现象是"卡有响应但读回来的全是垃圾"。

### 原第 56–60 行

> CRC7：多项式 x^7 + x^3 + 1 = 0x09，结果左移一位再补结束位 1
>
> ⚠ 图省事发 0xFF 的后果见文件头第 1 条。

## `devices/sd-spi/test_fat32.sh`

### 原第 2–7 行

> FAT32 只读层的宿主机测试（不需要板子、不需要 SD 卡）
>
> bash devices/sd-spi/test_fat32.sh
>
> 干两件事：造测试镜像 -> 用 gcc 编同一份 fat32.h 跑断言。
> 为什么要这么做见 test_fat32_host.c 的文件头。

## `devices/sd-spi/test_fat32_host.c`

### 原第 1–25 行

> test_fat32_host.c -- 在 PC 上单测 fat32.h（不需要板子、不需要 SD 卡）
>
> ⚠ **这是给宿主机 gcc 的，别拿目标工具链（cproc/qbe）编它** —— 它用
> <stdio.h>、64 位文件偏移，那些东西板子上没有。
>
> python3 devices/sd-spi/mk_testimg.py /tmp/fat32img
> gcc -Wall -Wextra -std=c11 -I devices/sd-spi \
> devices/sd-spi/test_fat32_host.c -o /tmp/test_fat32
> /tmp/test_fat32 /tmp/fat32img
>
> （或者一条 `bash devices/sd-spi/test_fat32.sh` 全干完。）
>
> 关键点
> fat32.h 只依赖一个原语 `sd_read_block(blk, buf)`。真机上它在 sd_spi.h 里
> （走软 SPI），这里换成"从镜像文件读"—— 同一份 FAT 解析代码，两边跑。
> 于是 BPB 偏移、簇号换算、目录项匹配、簇链跟随这些最容易写错又最难在板上
> 看清的地方，可以在 PC 上一次跑完；上板只剩"SPI 通不通"这一个变数。
>
> 镜像由 mk_testimg.py 生成，其中 real.img 的几何**照抄真卡**（240MB 的 TF
> 卡：卷在 2048、空分区表、1 扇区/簇、FAT 2x3749）。super.img 则专门覆盖
> 一簇多扇区 + 碎片文件 + 大小不是簇整数倍 —— 这几种情况板上一时半会碰不到，
> 而 fat32.h 的簇内偏移就是在那里最容易算错。

