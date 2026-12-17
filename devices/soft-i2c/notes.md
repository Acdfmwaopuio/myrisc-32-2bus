# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `devices/soft-i2c/soft_i2c.h`

### 原第 1–51 行

> soft_i2c.h -- 软件位翻转 I2C 主机（GPIO 准双向口 / 开漏）
>
> #define SI2C_SCL_BIT  3
> #define SI2C_SDA_BIT  2
> #include "soft_i2c.h"
>
> 定位
> 一个不依赖任何硬件 I2C 外设的 **bit-bang 主机**：CPU 直接翻 GPIO 的
> ODR/IDR，按 I2C 时序把字节一位一位送出去/收回来。仓库里第一份用户是
> `devices/mpu6050/mpu6050_bb.c`。
>
> 为什么用"头文件库"而不是 .c + .h：本仓库的 C 工具链一次只编一个源文件
> （cproc -> qbe -> 汇编器，见 tops/dbg/dbg_host.py 的 compile_c），所以库
> 以 **static 函数**的形式放在头里，#include 进来即可；不会有重复符号问题。
>
> 电气前提（很重要）
> I2C 是**开漏**总线：器件只会把线拉低，高电平靠上拉电阻。
> 本 SoC 的 GPIO 正好是准双向口（devices/gpio_reg.v）：
> 写 0 = 强拉低；写 1 = 释放（高阻，交给外部上拉）
> 所以"发 1"和"读"都要先释放（写 1）—— 这正是开漏的语义，天然合拍。
>
> ⚠ 板上 8 根 gpio 在本板 .cst 里全是 PULL_MODE=NONE（**没有内部上拉**），
> 上拉必须来自从机模块自带或外接电阻，否则两根线都拉不上去。
> 上电/复位后可以调用 si2c_lines_ok() 先确认空闲电平是高。
>
> 时钟
> I2C **没有最低时钟频率**，所以这里不需要精确分频：每个半周期空转
> SI2C_DLY 圈就够了。宁可慢也别超 400kHz（快速模式上限）。
> ⚠ 本 SoC 是微码 CPU，一条指令约 10 拍（见 doc/abi.md），所以 DLY 给个
> 小值（默认 8）就已经是几十~一两百 kHz 量级。
>
> 配置（在 #include 之前 #define，都有默认值）
> SI2C_GPIO_ODR / SI2C_GPIO_IDR   GPIO 的两个寄存器（默认 0xFFFF_F800/F804）
> SI2C_SCL_BIT / SI2C_SDA_BIT     初始位号（默认 3 / 2）
> SI2C_DLY                        半周期空转圈数（默认 8）
>
> 位号也可以在运行期用 si2c_config() 改 —— 排查接线（遍历引脚对）就靠它。
>
> 用法
> si2c_init();                                  // 释放两线 + 总线恢复
> if (!si2c_probe(0x68)) ...                    // 探地址
> si2c_write(0x68, 0x6B, buf, 1);               // 写寄存器
> si2c_read (0x68, 0x3B, buf, 14);              // 读寄存器（连读）

### 原第 75–80 行

> 运行期状态
>
> 本仓库后端已经支持具名全局变量（见 tools/cproc-qbe-cc/qbe-1.2/emit.c
> 里关于 `.int/.fill/.bss` 与符号寻址的说明），所以这里直接用 static 变量。

