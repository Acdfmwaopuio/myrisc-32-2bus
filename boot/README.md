# boot/ —— bootloader 的载荷（main.exe）生成与验证

这里只做一件事：**把 C 程序编成一份"裸二进制载荷"**，让 bootloader 从 TF 卡
上读出来、搬到 RAM 某个固定地址、跳过去执行。

bootloader 本身还没写。这个目录先把**契约**固定下来，并提供一个不依赖
bootloader 就能上板验证载荷的办法（不然载荷出问题时会分不清是载荷错还是
搬运错）。

```
boot/
  main.c          示例载荷：4 颗板载 LED 流水
  mkexe.sh        C 源码 -> build/main.exe（裸二进制）
  smoke.sh        main.exe -> build/smoke.hex（0x0 跳板 + 0x4000 载荷）
  smoke_check.py  上板跑 smoke.hex，用数据证明"载荷真的跑起来了"
  build/          产物（.gitignore 掉了，不进版本库）
```

## main.exe 的格式（= bootloader 的实现契约）

| 项 | 值 | 说明 |
|---|---|---|
| 容器 | **裸二进制** | 文件第 0 字节 = 加载地址上的第 0 字节，没有头 |
| 加载地址 | **0x4000** | data1-4 的第一字节 |
| 入口 | **0x4000** | 就是镜像第一个字节，那儿是 crt0 的 `_start` |
| 长度 | **文件大小** | 从 FAT32 目录项拿，不用解析头部 |

之所以敢做成"没有头"：加载地址和入口都由内存图钉死，长度 FAT 本来就有。
bootloader 那边因此只剩三件事 —— 读文件、`memcpy` 到 0x4000、跳过去。

### bootloader 怎么跳（C 里就能写）

跳到 0x4000 就是 `lui r1, 0x4` + `jalr zero, r1, 0` 两条指令。好消息是**不用
写汇编、也不用 inline asm** —— 把函数指针强转一下，cproc+qbe 出来的就是这两条：

```c
typedef void (*entry_t)(void);
((entry_t)0x4000)();
```

生成的是：

```asm
	li a0, 16384      // 0x4000，装得下 16 位有符号立即数
	jalr ra, a0, 0
```

（`li` 是 16 位有符号立即数，所以这条路只对 `0x0000-0x7FFF` 的跳转目标成立 ——
对我们的载荷窗口正好。）

## 怎么用

```bash
bash boot/mkexe.sh                    # -> boot/build/main.exe（156 字节）
bash boot/mkexe.sh foo.c /tmp/bar.exe # 换源文件 / 换产物

bash boot/smoke.sh                    # -> boot/build/smoke.hex
python3 boot/smoke_check.py           # 上板跑一遍，看数据（LED 顺便流水给你看）
```

`mkexe.sh` 会替你挡两个"运行期才炸"的坑（都是硬失败，不warn）：

* 载荷超过 16KB → 尾部落进 0x8000 以上的**未译码空洞**，北桥对空洞是
  "静默成功"（`done=ready=1`），读写不报错、只是全部丢失；
* 生成物里出现 `mul/div/rem` → 默认比特流把乘除单元裁掉了（`alu.v:62`），
  用了就是跑飞。数组下标 `a[i]`（`int*`）就会引入乘法，改用指针自增。

## 载荷的硬性限制

1. **整份载荷落在 0x4000-0x7FFF**（data1-4，16KB）。见上。
2. **不能碰 block0（0x0000-0x3FFF）**。crt0 把 `sp` 设成 0x4000 然后**向下**
   长 —— 0x2000-0x3FFF 是载荷的栈，0x0000-0x1FFF 是 bootloader 自己的代码。
3. **不能有 `*` `/` `%`**（乘除单元被裁）。
4. 载荷是**自足**的：`.text` / `.rodata` / `.data` 全在同一份镜像里，没有第二段
   要加载，也没有动态链接。

第 2 条值得多说一句：`sp = 0x4000` 恰好等于载荷基址，所以"栈从载荷底下往下长"
这件事是**内存图本身**决定的，不是巧合。要是哪天载荷挪到 0x5000，crt0 也得跟着
改（`MYRISC32_CRT0` 指的那个 `.s` 里 `lui sp, 0x4` 那一行）。

## smoke.sh / smoke_check.py：不用 bootloader 也能验证载荷

载荷自己跑不起来 —— 硬件复位向量硬连线到 0（`rtl-design/pcptr.v:35`），而下载器
只能写 RAM、不能设 PC。所以 `smoke.sh` 编一个两步走的镜像：

```
0x0000  跳板：lui r1, 0x4 / jalr zero, r1, 0
0x4000  载荷原样铺开（main.exe 的字节）
```

对 CPU 来说这和"bootloader 已经搬完、跳过去了"完全等价，差别只是这次的搬运工
是下载器而不是你的 bootloader。等 bootloader 写出来，这就是**对照组**：
两边现象不一样，问题一定在搬运/入口，不在载荷本身。

`smoke_check.py` 不靠眼睛看 LED，而是看数据：载荷是 C 程序，crt0 进来就
`addi sp,sp,-8; sw s0; sw ra`，往 0x3FF8/0x3FFC 各写一个字 —— 这两个字
**只有 CPU 真的执行到 0x4000 才会出现**（跳板镜像的空洞是填 0 下载的）。
实测：

```
停机后 PC = 0x0000405C  CUR_PC = 0x0000405C     <- PC 落在载荷段 0x4000-0x409C 内
0x3FF0..0x3FFF = 00000000 00000000 00004000 00004010
OK  0x3FF8(s0)=0x00004000  0x3FFC(ra)=0x00004010   <- ra = main 的地址
RESULT: PASS
```

顺带：脚本跑完会 `reset()` 放开 CPU，所以**退出后 LED 就在流水** ——
这时候抬头看板子才算"眼见为实"。

## `ld --payload` 是怎么来的

`myrisc32-none-abi-ld` 默认会对入口做校验：入口不在 0 就报错，理由是硬件复位
向量硬连线到 0，**上电镜像**从别处启动根本跑不起来。这条规矩对载荷没意义
（载荷本来就该在别处），所以加了 `--payload` 显式放行，并顺手打印
`入口 / 起始地址 / 字节数` 三个数 —— 写 exe 生成脚本时不用去翻符号表。

## 还没做

* bootloader 本体（读 FAT32 的 `MAIN.EXE` → 搬 0x4000 → 跳）。
  手上的积木：`devices/sd-spi/fat_read.c` 已经把"软 SPI 初始化 + 解析 BPB +
  扫根目录 + 跟 FAT 链读文件"都跑通了，缺的只是把内容写到 0x4000 而不是打串口。
* 头部/校验和。现在的格式下 bootloader 无法自检"这文件是不是我的"；
  要加就加在 `mkexe.sh` 里，别在 bootloader 里猜。
* 压缩、多段加载、返回值。都没到那一步。
