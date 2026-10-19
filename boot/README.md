# boot/ —— bootloader 与它的载荷（main.exe）

一件事：**上电从 TF 卡把 `MAIN.EXE` 搬进 RAM 的 0x4000，然后跳过去执行。**

```
boot/
  bootloader.c    上电跑的加载器（读卡 -> 搬 0x4000 -> 跳）
  mkboot.sh       bootloader.c -> build/bootloader.hex（可下载 / 可烧成上电镜像）
  bootcheck.py    上板验整条真实链路，并且**先擦干净 0x4000** 再让它搬
  main.c          示例载荷：4 颗板载 LED 流水
  mkexe.sh        C 源码 -> build/main.exe（**裸二进制**）
  smoke.sh        main.exe -> build/smoke.hex（0x0 跳板 + 0x4000 载荷）
  smoke_check.py  上板跑 smoke.hex，用数据证明"载荷真的执行到了 0x4000"
  build/          产物（.gitignore 掉了，不进版本库）
```

## 0. 跑起来

```bash
# 1. 生成载荷（裸二进制）
bash boot/mkexe.sh                      # -> boot/build/main.exe（156 字节）

# 2. 把 main.exe 拷到 TF 卡根目录，文件名必须是 MAIN.EXE（8.3 短名）

# 3. 编译并下载 bootloader（开发期：下载完直接跑）
bash boot/mkboot.sh                     # -> boot/build/bootloader.hex
python3 tops/dbg/dbg_host.py --port /dev/ttyUSB2 \
    --prog boot/build/bootloader.hex --no-run --no-verify
```

串口（`/dev/ttyUSB0` @115200）会打每一步；LED0 闪码表示失败，LED1 是拷贝进度心跳。
实测的一次成功输出：

```
=== bootloader: 从 TF 卡加载 MAIN.EXE ===
[1/5] 卡就绪  CMD0=0x01  CMD8=0x00  ACMD41 轮数=0  OCR=c0ff8000 CCS=1
[2/5] 卷@2048 簇=512B  FAT=2x3749扇区  根簇=2  数据区@9578
[3/5] MAIN.EXE 首簇=5 大小=156 字节
[4/5] 大小 OK（窗口 32KB，还能再放 32612 字节）
[5/5] 已搬到 0x4000：0542000005410000 ...
[>>] 跳 0x4000
```

> **不插第二根线也能看这些日志**（P3.5 调试控制台）：程序可以用
> `devices/dbg-con/dbg_con.h` 里的 `dbg_puts / dbg_hex / dbg_dec` 直接把字符
> 打到**调试口**（pin 69/70，和调试器共用那根板载 USB），主机在
> `myrisc32-none-abi-dbg.py` 里用 `con`（或 `c wait`）就能看到 —— 上面那个
> USB-TTL（`/dev/ttyUSB0`）可以不插。`boot/mkboot.sh` 已经把 `dbg_con.s` 链进
> 每个镜像，所以 `bootloader.c` 只是把 `uart_puts/uart_hex/uart_dec` 换成
> `dbg_*` 就行（**它现在仍走 uart1**，切换是下一步的事）。
> 代价：没有 FIFO，打印期间目标会被主机轮询拖慢；且 attach 之前的输出拿不回来
> （要先 `reset` 重跑）。细节见 `doc/debug-system-design.md` §3.8。

**让它变成"上电就跑"**（出厂形态）：`make full` 的**上电缺省程序现在就是这份
bootloader**，而且默认走**快的那条后端（SD 原生模式 4-bit）**（2026-10-17 起），
所以只剩重出比特流这一步 —— 它涉及综合，按 AGENTS.md §1 由人来做：

```bash
cd tops/dbg && make full build_save=1
```

`make full` 会先把 `boot/build/bootloader.hex` 从 `boot/bootloader.c` **现编**
（不用手动跑 `mkboot.sh`；`.c` / `devices/` 下的头文件 / qbe 一变就自动重编），
再把它拷成 RAM 的上电缺省镜像。要 SPI 模式（只有 4.16 KB/s）：
`make full mkboot_defs=`；换别的程序：`make full prog=<别的 hex>`。

⚠ 默认是 4-bit 原生模式，所以**别再拿 SPI 版的二进制去下**：卡一旦在 SPI 模式下
跑过就一直待在 SPI 模式，必须**拔插断电**才能回到原生模式（§0b），反之亦然。

⚠ 别再用以前那条 `make build_save=1 prog=../../boot/build/bootloader.hex`：那条链
**不带 `-D USE_USART`**，`uart_dev` 整块不在设计里，bootloader 的第一句
`uart_putc` 就会死在"等 tx_ready"上 —— 现象是上电没输出、LED 也不动。
`make full` 带 `USE_USART`，这也是它现在被设成默认的原因。
（`make` / `make bit` 不带 full，仍是 led_flow.s 流水灯。）

## 0b. 两条后端：SPI 模式 / SD 原生模式 4-bit

搬运逻辑只有一份，卡的后端是**编译期二选一** —— `boot/bootloader.c` 里只有
一处 `#include` 不同（`sd_spi.h` 和 `sd_native.h` 的接口是刻意对齐的：
`sd_init` / `sd_read_block` / `sd_ccs` / `sd_t_*` 同名同义）：

| 后端 | 编译 | 实测吞吐 |
|---|---|---|
| SPI 模式（`mkboot.sh` 的默认） | `bash boot/mkboot.sh` | 4.16 KB/s |
| **SD 原生模式 4-bit**（`make full` 的默认） | `MKBOOT_DEFS="-D BOOT_SD_NATIVE" bash boot/mkboot.sh boot/bootloader.c boot/build/bootloader_native.hex` | **41.2 KB/s** |

两种都跑同一条 `bootcheck.py` 验整条链路：

```bash
python3 boot/bootcheck.py --port /dev/ttyUSB1                                         # SPI 版
python3 boot/bootcheck.py --port /dev/ttyUSB1 --hex boot/build/bootloader_native.hex  # 4-bit 版
```

串口会打出行尾的 `[t ] 卡阶段 N 拍 = N ms（后端名）` —— 这个数**不是**传输时间
（载荷才 156 字节），而是"初始化 + 挂载 FAT + 几个 512B 块"的开销，正好是两条
后端差得最明显的地方。板上实测的 4-bit 版：

```
[t ] 卡阶段 3232252 拍 = 119 ms（SD 原生模式 4-bit）
```

（两次运行分别是 3232252 / 3220352 拍，很稳。）

### ⚠⚠ 换协议必须给卡断电（两个方向都是）

**SPI 模式和 SD 原生模式之间不能来回切**，必须把 TF 卡拔出来再插回去（插槽
VDD 跟着插拔通断，等于给卡 POR）：

* 卡一旦在 CS(DAT3) 拉低时收过 CMD0 就进入 SPI 模式，**一直待到断电**；
* 反过来，用 4-bit 原生模式读过之后，再发 SPI 的 CMD0 卡也**完全不响应**
  （实测：`sd_t_cmd0_r1 = 0xFF` —— SPI 的 CMD0 一个字节都没回，注意 P1 的
  空闲电平是正常的 0x3E，所以不是接线问题）。

所以调试时**别把两条后端的程序交替跑**，每次都要重新拔插一次卡。
另外 `devices/sd-native/` 下的独立程序（`sd_probe.c` / `fat_read.c`）同理。

## 1. main.exe 的格式（= bootloader 的实现契约）

| 项 | 值 | 说明 |
|---|---|---|
| 容器 | **裸二进制** | 文件第 0 字节 = 加载地址上的第 0 字节，没有头 |
| 加载地址 | **0x4000** | data1-4 的第一字节 |
| 入口 | **0x4000** | 就是镜像第一个字节，那儿是 crt0 的 `_start` |
| 长度 | **文件大小** | bootloader 直接从 FAT 目录项拿，不用解析头部 |

之所以敢做成"没有头"：加载地址和入口都由内存图钉死，长度 FAT 本来就有。
bootloader 那边因此只剩三件事 —— 读文件、搬到 0x4000、跳过去。

改这个契约要**同时**改三处，它们互为镜像：
`boot/mkexe.sh`、`boot/bootloader.c`（`BOOT_FILE`/`PAYLOAD_ADDR`/`PAYLOAD_MAX`）、
本文件。

### bootloader 怎么跳（C 里就能写）

跳到 0x4000 就是 `lui r1, 0x4` + `jalr zero, r1, 0` 两条。**不用写汇编、也不用
inline asm** —— 把函数指针强转一下，cproc+qbe 出来的就是这两条：

```c
typedef void (*entry_t)(void);
((entry_t)0x4000)();
```

生成的是 `li a0, 16384` + `jalr ra, a0, 0`。（`li` 是 16 位有符号立即数，所以
这条路只对 `0x0000-0x7FFF` 的跳转目标成立 —— 载荷入口 `0x4000` 在范围内。
注意载荷**窗口** 2026-10-17 已扩到 `0x4000-0xBFFF`，但入口仍固定 `0x4000`。）

## 2. bootloader 的行为

```
     ┌─ 失败：LED0 闪 n 下 + 串口一行 + 长停 ──┐
     ↓                                        │
  卡初始化 → 挂载 FAT32 → 找 MAIN.EXE → 查大小 → 拷贝到 0x4000 → 跳
```

**失败是重试，不是停机。** 卡没插、卡后来才插上、线松了一下 —— 这些都会自愈，
所以主循环是无条件 `for(;;)`，每轮报一次错然后重来。LED 一直闪就说明它还在试。

LED0 闪码：

| 闪几下 | 意思 |
|---|---|
| 1 | SD 卡没起来（CMD0/ACMD41 失败）—— 查接线、上拉、供电 |
| 2 | 卡起来了，但不是能认的 FAT32 |
| 3 | 根目录里没有 `MAIN.EXE` |
| 4 | 文件大小不对（0，或 > 32KB） |
| 5 | 读文件中途断了 / 搬完校验不过 |

LED1 在拷贝时每读一块翻一次，所以"灯在动"= 正在读。

### ⚠ LED2/LED3 用不了

`tops/dbg/pico_dbg_top.v:124` 是 `assign led = gpio_odr[3:0]`，而本板软 SPI 的
接线是 `MISO=gpio[2] MOSI=gpio[3] SCK=gpio[4] CS=gpio[5]` —— 也就是
**LED2 就是 MISO、LED3 就是 MOSI**。往 `gpio_odr[3:2]` 写东西等于把 SPI 两根线
按在地上（MISO 被按成 0 的现象尤其难查：卡怎么努力都读回全 0）。

所以 bootloader 里的 `leds()` **只动 `gpio_odr[1:0]`**，而且是拿 soft_spi 的
`sospi_odr` 影子做读改写（那里面存着 SPI 四根线的当前电平）。想要 4 颗灯做状态
显示，得把顶层改成 `assign led = gpio_odr[5:2]` 或另开一个 LED 寄存器，重出比特流。

## 3. 载荷的硬性限制

1. **整份载荷落在 0x4000-0xBFFF**（data1-4，各 8K，共 32KB；2026-10-17 由 16KB
   加深）。`mkexe.sh` 会在超界时硬失败。
2. **不能碰 block0（0x0000-0x3FFF）**。crt0 把 `sp` 设成 0x4000 然后**向下**长：
   0x2DBE-0x3FFF 是载荷的栈（bootloader 当前占 0x0000-0x2DBE，见 §5 的体积账），
   更下面躺着 bootloader 自己的代码。载荷把 bootloader 覆盖掉是无害的（那时候它
   已经死了），但别指望读回什么。
3. **不能有 `*` `/` `%`**：默认比特流把乘除单元裁掉了（`alu.v:62`），用了就是跑飞。
   `mkexe.sh` 会检查生成物。数组下标 `a[i]`（`int*`）就会引入乘法。
4. 载荷是**自足**的：`.text`/`.rodata`/`.data` 全在同一份镜像里，没有第二段要加载。

第 2 条值得多说一句：`sp = 0x4000` 恰好等于载荷基址，所以"栈从载荷底下往下长"
是**内存图本身**决定的，不是巧合。哪天载荷挪到 0x5000，crt0 也得跟着改
（`tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s` 里那行 `lui sp, 0x4`）。

## 4. smoke.sh / smoke_check.py：不用 bootloader 也能验证载荷

载荷自己跑不起来 —— 硬件复位向量硬连线到 0（`rtl-design/pcptr.v:35`），而下载器
只能写 RAM、不能设 PC。所以 `smoke.sh` 编一个两步走的镜像：

```
0x0000  跳板：lui r1, 0x4 / jalr zero, r1, 0
0x4000  载荷原样铺开（main.exe 的字节）
```

对 CPU 来说这和"bootloader 已经搬完、跳过去了"完全等价，差别只是这次的搬运工是
下载器而不是你的 bootloader。bootloader 出来之后它就是**对照组**：两边现象不一样，
问题一定在搬运/入口，不在载荷本身。

`smoke_check.py` 不靠眼睛看 LED，而是看数据：载荷的 crt0 一进来就
`addi sp,sp,-8; sw s0; sw ra`，往 0x3FF8/0x3FFC 各写一个字 —— 这两个字
**只有 CPU 真的执行到 0x4000 才会出现**（跳板镜像的空洞是填 0 下载的）。实测：

```
停机后 PC = 0x00004054  CUR_PC = 0x00004054     <- PC 落在载荷段 0x4000-0x409C 内
0x3FF0..0x3FFF = 00000000 00000000 00004000 00004010
OK  0x3FF8(s0)=0x00004000  0x3FFC(ra)=0x00004010   <- ra = main 的地址
RESULT: PASS
```

同一招也能验 bootloader —— 而且更狠一点：`boot/bootcheck.py` 会**先把 0x4000
那段擦成 0**，再放开 CPU 让 bootloader 跑一遍，然后才读回来比对。擦过之后还能
变回来，就只可能是这次从卡上搬过来的（否则"0x4000 里有正确字节"这件事，
上一次跑留下的也一样成立）。

```
$ python3 boot/bootcheck.py
下载 bootloader OK（11710 字节，重传 0 次）
已把 0x4000 起 256 字节擦成 0（对照组）
停机后 PC = 0x00004068
sha256 卡上/本地: ef3ce49030c1b36b / ef3ce49030c1b36b
载荷栈帧 0x3FF8(s0)=0x00004000  0x3FFC(ra)=0x00004010
ok   搬过来的字节和本地 main.exe 逐字节一致
ok   PC=0x00004068 落在载荷段，说明跳过去执行了
ok   载荷 crt0 的栈帧在（s0=0x4000, ra=0x00004010）
RESULT: PASS
```

跑完它会 `reset()` 放开 CPU，所以**退出后 LED 就在流水**。

## 5. 它站在谁的肩膀上

bootloader 自己几乎不干什么，全是复用：

| 库 | 干什么 |
|---|---|
| `devices/soft-spi/soft_spi.h` | GPIO 位翻转的 SPI 主机 |
| `devices/sd-spi/sd_spi.h` | SD 卡 SPI 模式：CRC7、命令帧、读块 |
| `devices/sd-spi/fat32.h` | FAT32 只读：挂载、找文件、跟簇链读 |
| `devices/std-uart/uart.h` | 串口（只想看进度时可以关掉） |

**体积是要算计的**：bootloader 在 16KB 的 block0 里从 0 开始铺，栈从 0x4000 往下长，
所以"镜像 + 栈 <= 16KB"。当前 11710 字节，栈余量 4674。`mkboot.sh` 会拦超限。

两个瘦身开关（头文件里的 `static` 函数**没有死代码消除** —— cproc 会把没调用到的
也发出来，所以用不到的部分必须显式关掉）：

```c
#define FAT32_NO_ROOTLIST 1   /* fat32.h 的根目录遍历（诊断用）*/
#define UART_NO_RX 1          /* uart.h 的接收侧 */
```

这两个开关是**这个架构的税**：哪天 cproc 会丢弃未引用的 static 函数，它们就该删掉。

## 6. 怎么验证

```bash
# 宿主机单测 FAT32 层（不需要板子/卡）：造 4 张镜像 + 37 条断言
bash devices/sd-spi/test_fat32.sh

# 诊断台：把卡/BPB/根目录每一步的原始值都打出来（bootloader 沉默时先跑它）
python3 tops/dbg/dbg_host.py --port /dev/ttyUSB2 \
    --prog devices/sd-spi/fat_read.c --no-run --no-verify
#   [root] 根目录（短名 / 属性 / 首簇 / 大小）:
#          <LFN>
#          README.TXT  attr=0x20  首簇=4  大小=13
#          <LFN>
#          MAIN.EXE  attr=0x20  首簇=5  大小=156

# 不用 bootloader 直接验载荷
bash boot/smoke.sh && python3 boot/smoke_check.py

# 验 bootloader 整条链路（擦 0x4000 -> 让它搬 -> 逐字节 + PC + 栈帧）
python3 boot/bootcheck.py
```

## 7. 还没做 / 下一步

* **多文件 / 子目录**：现在只认根目录里的一个 8.3 短名。长文件名、子目录都没有
  （`fat32.h` 里 LFN 项只是被跳过）。
* **校验和 / 头部**：现在的格式下 bootloader 无法自检"这文件是不是我的"。
  要加就加在 `mkexe.sh` 里，别在 bootloader 里猜。
* **回滚 / A-B 分区**：没有。卡一坏就起不来。
* **压缩**：没有。
* **上电缺省镜像**：开发期仍是下载进去的；出厂形态（上电就跑）走 §0 的
  `cd tops/dbg && make full build_save=1` 重出比特流 —— bootloader 自
  2026-10-17 起就是 `make full` 的缺省程序，不用再手敲 `prog=`。
