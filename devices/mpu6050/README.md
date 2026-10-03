# devices/mpu6050 —— 软件位翻转 I2C 驱动 MPU6050（用户串口交互）

阶段 0：不写任何 RTL，用 CPU 在 GPIO 上翻 I2C 位，先把真实从机打通，并通过
**用户串口**（`uart_dev`，pin73/74）收发数据。

## 文件

| 文件 | 作用 |
|---|---|
| `mpu6050_bb.c` | 主程序：MPU6050 寄存器语义 + 标定换算 + 用户串口菜单。**这是要上板跑的那支**。 |
| `i2c_find.c` | 排查用：打印 8 根 GPIO 的空闲电平，并遍历所有 (SCL,SDA) 引脚对扫总线。 |
| `mpu6050_term.py` | 用户串口终端（自动认 CH340，raw 模式，`Ctrl-]` 退出）。 |
| `../soft-i2c/soft_i2c.h` | **软 I2C 库**：位翻转主机（开漏时序、总线恢复、事务封装）。 |
| `../../tops/dbg/i2c_probe.py` | 主机侧排查：用 DM 直接 LB/SB GPIO 寄存器位翻转（不写程序、不下载）。 |

### 软 I2C 库（`devices/soft-i2c/soft_i2c.h`）

位翻转换在那份头文件里，本程序只剩 MPU6050 的寄存器语义、标定和菜单。
**头文件形式**：本仓库的 C 工具链一次只编一个 `.c`（cproc → qbe → 汇编器），
所以库以 static 函数放在头里，`#include` 进来即可，没有重复符号问题。

```c
#define SI2C_SCL_BIT 3          /* gpio[3] = pin 55 */
#define SI2C_SDA_BIT 2          /* gpio[2] = pin 49 */
#define SI2C_DLY     8          /* 每个半周期空转圈数 */
#include "../soft-i2c/soft_i2c.h"

si2c_init();                                  /* 释放两线 + 9 个 SCL 的总线恢复 */
si2c_lines_ok();                              /* 两线在释放时是否都被上拉读高 */
si2c_probe(0x68);                             /* 探地址 */
si2c_write(0x68, 0x6B, buf, 1);               /* 写寄存器 */
si2c_read (0x68, 0x3B, buf, 14);              /* 读寄存器（连读） */
si2c_config(scl, sda, dly);                   /* 运行期改引脚（i2c_find 就靠它） */
```

库文件头写清了电气前提（准双向口 = 开漏，板上无内部上拉）、为什么不需要精确
分频（I2C 没有最低时钟频率）、以及总线恢复的必要性（复位时从机常卡在半事务）。

## 怎么跑

```bash
# 1) 编译并下载（走调试口 /dev/ttyUSB1，不重新综合、不烧板）
python3 tops/dbg/dbg_host.py --port /dev/ttyUSB1 \
    --prog devices/mpu6050/mpu6050_bb.c --secs 60

# 2) 用用户串口交互（CH340；端口号会漂，用 by-id 认）
#    usb-1a86_USB_Serial-if00-port0
python3 - <<'PY'
import serial, time
s = serial.Serial("/dev/ttyUSB2", 115200, timeout=0.3)
time.sleep(0.5); print(s.read(4096).decode('utf-8', 'replace'))
s.write(b"s"); time.sleep(1.0); print(s.read(4096).decode('utf-8', 'replace'))
PY
```

**更省事：直接用自带的终端**（自动按 by-id 找 CH340，raw 模式，`Ctrl-]` 退出）：

```bash
python3 devices/mpu6050/mpu6050_term.py          # 需要 pyserial
```

板子上的比特流必须是带 `-D USE_USART` 的那份（`tops/dbg/build/pnr_uart_muldiv.log`
里记录的就是），否则用户串口被整块裁掉。

> 小提醒：`dbg.cst` 里 `uart1_rx`（pin74）也是 `PULL_MODE=NONE`。没接上位机时
> 这根脚悬空，噪声会让程序收到乱字节（表现为自己往外打帮助）。接上 USB-TTL、
> 或给它一个上拉就安静了。

### 交互命令

| 键 | 作用 |
|---|---|
| `i` | 读 WHO_AM_I(0x75) |
| `w` | 唤醒（PWR_MGMT_1 ← 0） |
| `a` | 读加速度/温度/陀螺（0x3B..0x48 一次连读 14 字节） |
| `c` | **静止校准**：128 次采样求陀螺零偏 + 加速度失调（校准时保持静止且水平） |
| `s` | 扫总线（0x08..0x77） |
| `x` | 软复位（PWR_MGMT_1 ← 0x80） |
| `p` | 打印 GPIO 的 ODR/IDR（接线自检） |
| `h`/`?` | 帮助 |

### 校准（`c`）在做什么

```
'c' -> gyro bias: -1.6 0.2 0.0 dps
       accel off: -382 15 -1144 LSB
'a' -> ACCEL x=-452 y=88 z=15276          TEMP raw=-2864 (28.1 C)
       GYRO  x=-203 y=31 z=-4
       CAL   acc -4 4 1002 mg   gyr 0.0 0.0 0.0 dps     ← 校准后才打这一行
```

* **陀螺零偏**与姿态无关，扣掉之后静止时三轴都是 0.0 dps（不扣的话 X 轴约
  -1.6 °/s，积分成角度会一直漂）。
* **加速度失调**是按"校准时重力 = (0,0,+1g)"推的，所以**必须平放**。扣完之后
  |a| ≈ 1000 mg，正是 1g（校准前 z 只有约 0.93g）。
* 校准值写在 RAM `0x3040`（`+0x18` 是有效标志 `0xCA1`），**掉电/重新下载就没了**；
  零偏还会随温度漂，所以正经用法是每次上电校一次。
* 换算只用移位 / 加减 / "减法除法"（默认构建裁掉乘除单元）；被除数最大 3.3e7、
  几千次减法，毫秒级。

另外程序把结果写进 RAM 的 `0x3000`（8 个字；必须在程序映像之外——
映像约 8.3K，早先放 `0x0F00` 会盖住自己的代码），主机 HALT 之后可直接读回来核对，
不依赖串口：`+00` WHO_AM_I、`+04` 是否 ACK、`+08..` 加速度/温度/陀螺、`+1C` 状态位。

## 接线与电气（重要）

```
MPU6050            Tang Nano 20K (tops/dbg/dbg.cst)
  SDA  ->  gpio[2] = FPGA pin 49
  SCL  ->  gpio[3] = FPGA pin 55
  VCC  ->  3.3V            ← 必须确认！
  GND  ->  GND             ← 必须确认！
  AD0  ->  GND（地址 0x68；接高是 0x69，程序的 's' 两个都能扫到）
```

* `.cst` 里 8 根 gpio **全部 `PULL_MODE=NONE`，板上没有内部上拉**，I2C 的上拉
  必须来自从机模块自带（GY-521 一般有 4.7k）或外部电阻。
* 空闲时 `p` 命令应打印 **IDR 的 bit2/bit3 = 1**（即 SDA/SCL 都被上拉到高）。
  实测本板 2026-10-03：`IDR=0x0e`（bit1/2/3 为高），说明上拉在。
* 8 根脚的球号/丝印对应：`gpio[0]=79, [1]=86, [2]=49, [3]=55, [4]=48,
  [5]=51, [6]=54, [7]=56`。**排针丝印的"第几个脚"和这些编号不是一回事**，
  接线时要按球号核。

## 当前状态（2026-10-03）：**通了**

板上实测（`SDA=pin49/gpio[2]`、`SCL=pin55/gpio[3]`、AD0 接地）：

```
banner: WHO_AM_I(0x75) = 0x68  OK (MPU6050)
'p'  ODR=0xff  IDR=0xde
'i'  WHO_AM_I = 0x68  OK
's'  scan: 0x68
'a'  ACCEL x=-320 y=40 z=15160
     TEMP raw=-2928（≈27.9C） GYRO x=-204 y=46 z=0
结果块 0x3000: who=0x68 who_ok=1 accel_z=0x4000(=16384, 1g)
```

对调 SDA/SCL 分配则 `no ACK`（符合预期，说明扫描是有效的）。**接线一直是对的。**

### 卡了半天的真正原因：变量右移被编成左移

`i2c_wbyte` 原来写的是

```c
for (i = 7; i >= 0; i = i - 1)
    i2c_wbit((int)((b >> i) & 1u));      /* ← i 是变量 */
```

而这个 C 后端把"寄存器移位量"编成了**左移**（ISA 的移向由 `rs2[5]` 决定，
R 型 `shr` 实测不右移）。于是发出去的 I2C 地址字节**高 7 位全是 0**，
任何从机都不会 ACK —— 现象却是"时序、电气、上拉样样正常，就是没人应答"，
所以一直在查接线和供电。**排查思路的教训**：当"电气全对但协议无响应"时，
先把**实际发出去的字节**打出来核对（哪怕用一个 GPIO 当调试位），
不要只验证引脚电平。

修法：`i2c_wbyte` 改成常量展开（见下面工具链那张表里 `Oshr` 一行），
并把 `uart_hex` 也从变量移位改成常量展开——正因如此，之前 `p` 打印的
`ODR=0x0f` 其实是 `0xff` 被 `uart_hex` 打错了，一度误判成"只存低 4 位"。

## 这次的工具链修复（为了让 C 写得动这段程序）

C 工具链此前只被"全 int、无字符串、变量都留在寄存器里"的程序覆盖过。写这个
程序时连撞七个真 bug，都在 `tools/` 里修了（每个都写了"为什么"的注释）：

| 位置 | 问题 | 现象 |
|---|---|---|
| `myrisc32/emit.c` `Oextsb/Oextub/Oextuh` | 发了 ISA 里不存在的 `andi` | 任何用 `char`/字符串的 C 程序**汇编不过** |
| `myrisc32/emit.c` 序言/`RSlot`（`Oload`/`Ostore`） | `s0` 是帧底，而槽位偏移是相对帧顶的负数 | **溢出到栈槽的局部量落在帧外**，一调用被调函数就被踩；症状是"变量一多就算错" |
| `myrisc32/emit.c` `Ocopy` 的栈槽路径 | ① 寄存器→槽发成了"从槽取指针、再往那个地址存"；② 另一条用 `sp` 而不是 `s0` | 同一个局部量**写用一条路、读用另一条**，更新丢失 —— 实测 `stat \|= 1` 之后判断仍为假，串口 banner 打"WHO_AM_I 失败"、同一轮 DM 读结果块却写着 `who_ok=1` |
| `myrisc32/emit.c` 常量暂存 / `fixmem` | 把常量装进 `t0` 当暂存，而 **`t0` 是可分配的**（不在 RGLOB 里），`arg[0]`/`to` 可能正是它 | `li t0, c` 覆盖掉操作数，再 `xor t0, t0, t0` 恒为 0 —— QBE 把 `a >= b` lower 成 `1 ^ (a<b)`，比较结果恰好分到 t0，于是**有符号 `>=` 编出来恒假**、`while (v >= n)` 一次都不进。改用 **`gp`**（在 RGLOB 里、分配器永不分配、生成代码也从不使用）当暂存 |
| `myrisc32/emit.c` `Oshr`（寄存器移位量） | 没管 ISA 的移位方向位，`shr rd, rs1, rs2` 实际是**左移** | `(b>>i)&1` 在 i>0 时恒为 0 —— 逐位发 I2C 地址时高 7 位全发成 0，**任何从机都不 ACK**，而时序/电气/上拉样样正常，为此反复怀疑接线和供电。改成先 `gp = 移位量 \| 0x20` 再 `shl` |
| `assembler/src/ldcore.c` `assign_bases` | `cursor` 被每段重置为 0 | `.text`/`.rodata`/`.data` **都落在地址 0**，数据覆盖代码，复位后执行数据 |
| `qbe-1.2/emit.c`（核心）数据段指令 | 发 `.int` / `.fill` / `.bss`，而本仓库汇编器三个都不认 | **具名全局变量整个是坏的**：未初始化的全局量既不占空间也没初值。改成 `.word` / N 行 `.byte 0` / `.data` |
| `myrisc32/emit.c` 具名全局的直接存取 | 发 `<sym>, t0` 这种汇编器不认的伪指令 | 改成 `lui gp, sym; addi gp, gp, sym` 再 `[gp+0]` 间接访问 |

**变量的右移**：ISA 的移位是**统一移位**，方向由**移位量自己的 bit5** 决定
（`rtl-design/alu.v`）：

```verilog
wire        shift_sign = p2[5];
wire [4:0]  shift_bits = p2[4:0];
OP_GSHL: get_result = shift_sign ? p1 >> shift_bits : p1 << shift_bits;
```

* 立即数那条（omap 的 `shri %=, %0, %1`）由**汇编器**把 simm[5] 置 1，所以
  常量右移一直是对的；
* 寄存器那条原来没人管 bit5，`shr rd, rs1, rs2` 于是退化成**左移** —— 这正是
  当初 `(b>>i)&1` 恒为 0、I2C 地址高 7 位全发成 0 的根因。现在 emit.c 先发
  `gp = 移位量 | 0x20` 把 bit5 补上（`gp` 在 RGLOB 里、分配器永不分配，当暂存
  安全）。实物已验：`0x8000>>i`（i=0..7）、`(0xF0>>i)&1`、`0xDEADBEEF>>2i`
  全部正确，且左移不受影响。
* ⚠ 两点要知道：`>>` 是**逻辑**右移，**没有算术右移**（负数右移拿不到符号
  扩展）；移位量只取 [4:0]，≥32 是未定义行为（C 里本来也是 UB）。

修完后，既有回归仍全过：
`bash test-instr/autotest/run.sh`（19 条 I/R）与
`bash test-instr/autotest/run_dma_c.sh`（C 工具链端到端）都是 PASS。

**具名全局变量**：后端给全局量发的是 `.int` / `.fill` / `.bss`，而本仓库的
汇编器只有 `.byte/.word/.asciz/.ascii/.align/.org` 和 `.text/.rodata/.data`
（`tools/assembler/src/object.h` 的 SecId 只有三个段）—— 三样它**都不认**，
于是未初始化的全局量既不占空间也没初值，**具名全局整个是坏的**（访问它的
`<sym>, t0` 伪指令也编错）。修法：
* `qbe-1.2/emit.c`：`.bss` → `.data`、`.int` → `.word`（4 字节小端，语义一致）、
  `.fill N,1,0` → N 行 `.byte 0`；
* `myrisc32/emit.c`：具名全局的直接存取改成 `lui gp, sym; addi gp, gp, sym`
  再 `[gp+0]` 间接访问（gp 在 RGLOB 里、分配器永不分配）。
实物验证：一个 `static int counter` + `static unsigned char buf[8]` 的测试程序，
结果字读回 `[0,1,3,6,10,15,21,28]`，与期望逐项一致。软 I2C 库的模块状态
（当前引脚号、延时）就靠它。

**引脚定位器已经可用**：`i2c_find.c` 改用软 I2C 库 + `si2c_lines_ok()` 之后，
板上只报一条命中 `FOUND scl=gpio[3] sda=gpio[2] addr=0x68`，跳过 50 对没有
上拉的组合。**之前"每对引脚都能扫到所有地址"不是编译器的锅，而是悬空引脚**：
没有上拉的脚 ODR 释放后电平随机，读 0 就被当成 ACK。

## 寄存器（MPU6050）

| 偏移 | 名字 | 说明 |
|---|---|---|
| 0x19 | SMPLRT_DIV | 采样率分频 |
| 0x1A | CONFIG | DLPF |
| 0x1B/0x1C | GYRO_CONFIG / ACCEL_CONFIG | 量程 |
| 0x3B..0x40 | ACCEL_XOUT_H.. | 加速度 6 字节（大端） |
| 0x41..0x42 | TEMP_OUT | 温度 2 字节 |
| 0x43..0x48 | GYRO_XOUT_H.. | 陀螺 6 字节 |
| 0x6B | PWR_MGMT_1 | bit6=SLEEP，复位值 0x40（睡着的） |
| 0x75 | WHO_AM_I | 固定 0x68 |
