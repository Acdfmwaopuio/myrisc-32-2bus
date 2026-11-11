# autotest — I/R 型指令微码回归测试

针对「把 pc+4 并入取指公操作、各指令体去掉自己的 `end_instruct`」这次微码改动，
验证 19 条 I 型 / R 型指令仍然正确执行。

> 注：本目录只做测试。`data/*.hex` 与 `mcode_srcs/` 是被测对象，不属于测试。

## 一键运行

```bash
bash test-instr/autotest/run.sh          # 19 条 I/R 回归
bash test-instr/autotest/run_muldiv.sh   # 6 条乘除，单独跑
bash test-instr/autotest/run_mem.sh      # lui / lw / lbu / sw / sb，单独跑
bash test-instr/autotest/run_jmp.sh      # jal / jalr，单独跑
bash test-instr/autotest/run_br.sh       # 6 条条件分支 × 2 方向，单独跑
bash test-instr/autotest/run_intr_cpu.sh # 中断（CPU 级：iret 返回地址等），单独跑
bash test-instr/autotest/run_iret_branch.sh # 中断返回地址：**分支生效后立刻被中断**，单独跑
bash test-instr/autotest/run_auipc.sh    # auipc：立即数取址 + PC 相对配对（auipc+addi），单独跑
bash test-instr/autotest/run_pic.sh      # C 工具链生成的是位置无关代码（纯编译/链接，不用仿真）
bash test-instr/autotest/run_c_ops.sh    # 后端新增操作：16 位读写 / 算术右移（整机仿真核对数值）
bash test-instr/autotest/run_timer_cpu.sh # 定时器（CPU 级：MMIO 地址 + irq0(T0)/irq1(T1) 接线）
bash test-instr/autotest/run_ramwin.sh   # 宽 RAM + 窗口适配器对拍旧 hsb_ram
bash test-instr/autotest/run_dma.sh      # DMA 控制器（组件级，自带内存+虚拟 GPIO）
bash test-instr/autotest/run_dma_vs_cpu.sh # CPU 搬 RAM->GPIO 的拍数基线（DMA 对照组）
bash test-instr/autotest/run_owner.sh    # 北桥所有权 mux + 违规通道（组件级，绕开 CPU）
bash test-instr/autotest/run_dma_e2e.sh  # **整机级**：CPU 程序（汇编）真的去使用 DMA
bash test-instr/autotest/run_dma_c.sh    # 同一件事的 **C 版** —— 顺带跑通 C 工具链
bash test-instr/autotest/run_uart.sh     # 串口设备 uart_dev（组件级，自带 FIFO）
bash test-instr/autotest/run_uart_irq.sh # UART TX 水位中断（**整机级**：TXWMK 复位=排空 -> irq5 -> ISR -> iret）
bash test-instr/autotest/run_sdram.sh    # SDRAM 设备（北桥 11/12）CPU 级端到端（真颗粒模型）
bash test-instr/autotest/run_sdram_exec.sh # **程序住在 SDRAM 里执行**的吞吐量（与住 block0 对拍）
```

退出码：`0` = 全过；`1` = 有失败 / 超时 / 汇编编译错误。
所有中间产物都在本目录 `build/`（已被根 `.gitignore` 忽略）。

## 输出格式（给 LLM agent 解析）

```
    marker A (r15=0x000000aa) 出现在第 285 拍
  PASS  shli   r3 got=0x00000028
  FAIL  muliu  r6 got=0x00000000 exp=0x0000001e
AUTOTEST SUMMARY: 19/19 PASS, 0 FAIL
AUTOTEST RESULT: PASS          # 或 FAIL (...)
```

判据就一行：`grep '^AUTOTEST RESULT: PASS' build/autotest.log`。

十五套测试的结论行互不重名（**唯一例外**见下表脚注），脚本各自 `grep` 自己那一行：

| 套件 | 结论行 | 日志 | 波形 |
|------|--------|------|------|
| `run.sh` | `AUTOTEST RESULT: PASS` | `build/autotest.log` | `build/autotest.vcd` |
| `run_muldiv.sh` | `MULDIV RESULT: PASS` | `build/muldiv.log` | `build/muldiv.vcd` |
| `run_mem.sh` | `MEM RESULT: PASS` | `build/mem.log` | `build/mem.vcd` |
| `run_jmp.sh` | `JMP RESULT: PASS` | `build/jmp.log` | `build/jmp.vcd` |
| `run_br.sh` | `BR RESULT: PASS` | `build/br.log` | `build/br.vcd` |
| `run_intr_cpu.sh` | `INTR_CPU RESULT: PASS` | `build/intr_cpu.log` | `build/intr_cpu.vcd` |
| `run_iret_branch.sh` | `IRET_BR RESULT: PASS` | `build/iret_branch.log` | `build/iret_branch.vcd` |
| `run_auipc.sh` | `AUIPC RESULT: PASS` | `build/auipc.log` | `build/auipc.vcd` |
| `run_pic.sh` | `PIC RESULT: PASS` | 直接打 stdout（无日志/波形） | — |
| `run_c_ops.sh` | `C_OPS RESULT: PASS` | `build/c_ops.log` | — |
| `run_timer_cpu.sh` | `TIMER_CPU RESULT: PASS` | `build/timer_cpu.log` | `build/timer_cpu.vcd` |
| `run_ramwin.sh` | `RAMWIN RESULT: PASS` | `build/ram_win.log` | — |
| `run_dma.sh` | `DMA RESULT: PASS` | `build/dma.log` | — |
| `run_dma_vs_cpu.sh` | `DMA_VS_CPU RESULT: PASS` | `build/dma_vs_cpu.log` | — |
| `run_owner.sh` | `OWNER RESULT: PASS` | `build/owner.log` | `build/owner.vcd`（`+vcd`）|
| `run_dma_e2e.sh` | `DMA_E2E RESULT: PASS` | `build/dma_e2e.log` | — |
| `run_dma_c.sh` | `DMA_E2E RESULT: PASS` ※ | `build/dma_e2e_c.log` | — |
| `run_uart.sh` | `UART RESULT: PASS` | `build/uart.log` | — |
| `run_uart_irq.sh` | `UART_IRQ RESULT: PASS` | `build/uart_tx_irq.log` | `build/uart_tx_irq.vcd` |
| `run_sdram.sh` | `SDRAM RESULT: PASS` | `build/sdram.log` | `build/sdram.vcd` |
| `run_sdram_exec.sh` | `EXEC RESULT: PASS` ×2 ※2 | `build/sdram_exec_{bram,sdram}.log` | `build/sdram_exec_{bram,sdram}.vcd` |

> ※ `run_dma_e2e.sh`（汇编版）与 `run_dma_c.sh`（C 版）**故意共用同一个 tb**
> （`dma_e2e_tb.v`），所以结论行相同、判据也完全相同 —— 这样跑一遍就同时证明
> "DMA 能用"和"C 工具链能用"，而且两者的结果字逐项可比。日志文件不同，
> 按日志 grep 不冲突。
>
> ※2 `run_sdram_exec.sh` 是**同一份程序放两个地方各跑一遍**（`+case=bram` 住
> block0、`+case=sdram` 住 SDRAM），所以一个脚本里出两行 `EXEC RESULT`，
> 两行都必须是 PASS；日志分文件，`build/sdram_exec_metrics.txt` 里是抽取好的
> `METRIC <case> <name> <value>` 指标行。

### 串口设备测试（`run_uart.sh`）

| 文件 | 跑什么 | 结论行 |
|------|--------|--------|
| `uart_dev.v`（`devices/std-uart/`）| 总线从机 + `std-uart` 收发 + RX/TX 两块大 FIFO，**不跑 CPU / 北桥**，tb 直接当总线主机；`rx` 接 `tx` 做环回 | `UART RESULT` |
| `run_uart.sh` | 编译 `uart_dev_tb.v` + 设备 + FIFO + 两个 std-uart 实现 | — |

49 项：复位值（`DIV=116` / `tx_ready=1` / `rx_empty=1`）、`DIV` 读写回环、
单字节环回（顺带验 TX FIFO 空->非空的首字节）、多字节先入先出（连写不等
`tx_ready`）、"一次读 = 恰好弹出一个"、发送中 `tx_busy=1` 但 `tx_ready` 仍为 1
且可继续排队、写满 RX FIFO（2047 可用）、写满 TX FIFO 后 `tx_ready=0` 并恢复、
`tx_empty`（STAT[5]：空闲=1 / 发送中=0 / 发完回 1，且 TX FIFO
还有排队字节时不许提前为 1 —— 专门守着"两帧之间 tx_busy 有一拍为 0"那个坑）、
FIFO 容量/剩余容量寄存器（`TXREM`/`RXREM`/`FICAP`：复位 2047、满 0、与白盒占用
对拍、写只读无效）、**中断水位寄存器**（`TXWMK`/`RXWMK` 复位 2047 = 排空/收满、
可读写、`irq_rx`/`irq_tx` 两条电平线随之变化）。

**`run_uart_irq.sh` 是另一回事：它跑整颗 SoC**，只为把"发送水位中断"这条横跨
四个模块的链验穿（组件测试碰不到）：

```
写 DATA -> TX FIFO 排空（TXWMK 复位值 = 2047 = 排空）
        -> uart_dev.irq_tx（电平）-> irq_map[5] -> nb_irq_lines[5]
        -> intr_ctrl 挂 irqs[5] -> CPU 进 ISR @0x100
        -> ISR 写 0x3F4 + W1C 清挂起 -> iret 返回 -> **不重入**
```

⚠ irq5 是**电平**（FIFO 空时一直为 1）。程序把 `isr_trig_type` 的 bit5 配成
**上跳沿**，把它当"一次发送完成事件"用，所以 W1C 之后不会风暴；电平模式下的
规矩是 ISR 必须让条件消失（关使能 / 继续写数据）。

`uart_tx_irq.asm` 连写 3 个字节，等 `STAT[5]`（tx_empty）后写证据字
`0x3F0=0x5A5A`；ISR 写 `0x3F4=0xA5`。tb 判 8 项：向量槽 `isr_addr[5]=0x100`、
`nb_irq_lines[5]` 出现过高电平、`irqs[5]` 被置起过、pc 到过 0x100、
**只进 1 次 ISR**、两个证据字、结束时 `irqs[5]=0`。

> ⚠ 程序里 `DIV=8`（一帧 90 拍）**不是随便取的**：CPU 写一个字节要 ~60 拍，
> 取 `DIV=1`（一帧 20 拍）时 TX 会在两个字节之间排空，于是"每写一个字节就
> drain 一次"、看到 3 个 `tx_empty` 上升沿 —— 那是**电平的正常语义**（队列空
> 了就是空了），不是 bug。`DIV=8` 让线速慢于 CPU，FIFO 不空，整批只 drain
> 一次，与板上 `DIV=233`（一帧 2340 拍、CPU 一字节 ~66 拍）的情形一致。

设备本身的寄存器表和注意事项见 `agent/USART.md`。

> ⚠ tb 里波特率取 `DIV=1` 只是为了跑得快（位周期 2 拍）。`DIV=0` 时
> `uart_rx_std_impl` 的两级同步器带来的 1 拍相位偏差正好等于一个位周期，
> 采样点压在跳变沿上，只有约一半的帧能收对 —— **这是器件的固有限制，不是 bug**。

### DMA 相关的测试分五类，别混

| 类别 | 文件 | 跑什么 | 结论行 |
|------|------|--------|--------|
| **组件测试**（引擎本身） | `dma_tb.v` + `run_dma.sh` | 只例化 `dma_ctrl` + 一块真 `wide_ram`/`ram_win_adapter` + 虚拟 GPIO（真 `gpio_reg` + 32 位记录器），tb 自带小译码器当北桥。**不跑 CPU / 微码 / 汇编** —— 54 项，秒级 | `DMA RESULT` |
| **性能对照**（CPU 侧基线） | `dma_vs_cpu.asm` + `dma_vs_cpu_tb.v` + `run_dma_vs_cpu.sh` | 整个 SoC + 微码；跑 5 条指令的 `RAM -> GPIO` 拷贝循环，量**拍/样本**并和 DMA 的 6.00 对比 | `DMA_VS_CPU RESULT` |
| **所有权 / 违规** | `owner_tb.v` + `run_owner.sh` | 只例化 `north_bridge_v2` + `bus_ctrl_reg` + 两块真 RAM；tb **绕开 CPU**，直接以两个总线主机的身份驱动 h0/h1 —— 35 项 | `OWNER RESULT` |
| **整机级**（程序真的用 DMA） | `dma_e2e.asm` + `dma_e2e_tb.v` + `run_dma_e2e.sh` | **整个 SoC + 微码 + 汇编**：CPU 程序自己填数据、故意违规、正常搬运、收回所有权、逐字比对 —— 20 项 | `DMA_E2E RESULT` |
| 宽 RAM 对拍 | `ram_win_tb.v` + `run_ramwin.sh` | 新旧 RAM 实现打同一组总线激励、读回窗口逐位对拍 | `RAMWIN RESULT` |

四层分界很清楚：

- **组件测试（`run_dma`）里没有总线、没有北桥、没有所有权** —— 它自带 mini 译码器
  把内存和 GPIO 挂上去，测的是"引擎搬得对不对"；
- **所有权测试（`run_owner`）里没有 DMA 引擎** —— 它直接扮演两个主机，测的是
  "北桥让谁碰谁、撞车了怎么办"；
- **整机级（`run_dma_e2e`）才是"程序能不能把 DMA 用起来"** —— 它同时经过 CPU、
  微码、北桥、`bus_ctrl_reg`、`dma_ctrl` 和设备，是唯一能发现"寄存器地址写错、
  所有权忘收回"这类**程序侧**错误的套件（这两种错在组件级测试里根本不可能出现，
  因为它们都假设主机是 tb 扮演的、地址是 tb 直接驱动的）；
- **性能对照里没有 DMA 在搬**，它量的是 CPU 侧基线。

#### `run_dma_e2e` 为什么值得单独存在

写它的时候一次就抓到两个只有整机级才会犯的错：

| 症状 | 真因 |
|---|---|
| `PERR.dev = 0`（撞 block0），DMA 拿 `0x12` 当源地址 | 程序把 OWN 写在 `0x20(r9)`，而 `r9` **已经是** `bus_ctrl_reg` 的基址 → 算出来是 `0xFFFF_FC40`，`addr[5]=0` 让它落进 **`dma_ctrl`**，`addr[4:2]=0` 正好是 **SRC 寄存器** |
| 64 个字全不匹配 | 搬完只收回了 data4 的所有权，而比对要**读 data1** → CPU 一读源就违规、拿回 0 |

两者现象都像"桥坏了"，其实都是程序写错 —— 所以这条线必须有用例。

> 它同时是**判据 B** 的现场证据：程序在等 DMA 的循环里数圈数（实测 10 圈），
> 说明等待期间 CPU 确实在跑；而且它**独立于程序自报**，另外从 DMA 主机口
> 数了一遍写事务（违规那一刻 0 笔、正常那次恰好 64 笔），并直接从 RAM 逐字
> 比对了 data1 与 data4。

#### C 工具链（`run_dma_c.sh`）—— 顺带修好了五处

`dma_e2e.c` 是同一件事的 C 实现。写它之前 **C 工具链在新内存图下基本是坏的**，
五个问题依次暴露（前三个是"编不过/跑不对"，后两个是这次追数组下标时挖出来的）：

| # | 症状 | 真因 | 修法 |
|---|---|---|---|
| 1 | `make full_c_compile` 开箱即坏 | `Makefile` 的 `CPROC` / `QBE` 写的是绝对路径 `/home/user/srcs/cproc-qbe-cc/...`，那个目录**不存在**（工具链在仓库的 `tools/` 下） | 改成 `$(ROOT)/tools/...` |
| 2 | C 程序的**栈是悬空的** | qbe 的 myrisc32 后端把 crt0 的栈顶硬编码在 `qbe-1.2/myrisc32/emit.c`。新内存图下 RAM 只有低 32K，那里的 `lui sp, 0x10` 指向 `0x10000` 的空洞。**源码早就改了，但 qbe 二进制没重编** | 重编 qbe，并像汇编器那样加"源码 → 二进制"的规则 |
| 3 | **任何局部变量溢出到栈槽的 C 函数都编不过**：`die("no match for load(w)")` | `emit.c` 的 `Ocopy` 从栈槽取值写的是 `i->op = Oload; goto Table;`，而 **`omap` 表里没有任何 load 条目**（load 是在 `case Oload` 里单独发的） | 直接发 `lw rd, sp, off` |
| 4 | **用数组下标的 C 程序算错下标** | `emit.c` 里 `case Oextsw/Oextuw:` 注释写"32-bit target: no-op"然后直接 `break` —— 语义上确实恒等，但**这条指令仍然定义 `to`、使用 `arg0`**，寄存器分配器按它分配寄存器。不发指令 = `to` 从没被写过，后续读到垃圾。C 里 `a[i]` 的 `i` 是 `int`、地址计算要 `long`，正好走 `extuw` | 发一条 `mv %=, %0` |
| 5 | 常数移位被汇编器拒绝：`错误：期望寄存器 (opcode=21 shl)` | 汇编器的 `shl` 只收寄存器，立即数形式是 `shli`；而 omap 里 `{ Oshl, Ki, "shl %=, %0, %1" }` 遇到常数会发 `shl rd, rs, 2` | `Oshl` 的 `arg[1]` 是常数时发 `shli`（配合第 6 条） |

第 3 条最隐蔽：现有的 C 例子（`legacy/usart/*.c`）都太小、局部变量不溢出，
所以一直没暴露；`dma_e2e.c` 有 6 个局部变量，一写就死。第 4 条更险 ——
它**不报错**，只是把下标算成源数据常量。

> **第 6 条不是 bug、但会咬人**：乘除单元在 `alu.v:62` 被 `ifdef USE_MULDIV`
> 整块裁掉，而**默认构建不带这个开关**（板级也一样）。所以 `mul` 出来的指令
> 算出的是垃圾。
> 新增的后端强度削减（补丁 `0004`）把**乘以 2 的幂**削成左移：
>
> | 写法 | 生成 | 默认构建 |
> |---|---|---|
> | `a[i]`（`int *`）、`i * 4`、`i * 2` | `shli` | ✅ 能用 |
> | `i * 3`、`/`、`%` | `mulu` / `divu` | ❌ 垃圾，得加 `-D USE_MULDIV` |
>
> `dma_e2e.c` 的填源/比对循环**故意用 `a[i]` 下标**来压这条路径；
> `run_dma_c.sh` 会静态检查生成的汇编里没有 `mul/div`。
>
> ⚠ 这个削减做在 **isel** 而不是 emit：emit 之前 `fixarg()` 已经把常量物化成
> `li t0, C` + 寄存器了，那时候看不到"常量是几"。而且判据必须用
> `rtype(rx) == RTmp` —— `isreg()` 只认物理寄存器，isel 阶段操作数还是临时，
> 用它会让这条削减**静默失效**（也踩过）。

C 版实测 **19398 拍**（汇编版 12560 拍）—— 慢在运行时代码更啰嗦，但**20 项
结果字与汇编版逐项一致**。同一套判据同时覆盖两个版本，这本身就说明两者的
语义是等价的。

> **C 工具链现在就在仓库里**：`tools/cproc-qbe-cc/`（cproc + QBE + 本项目自己写的
> `myrisc32` 后端），它自己的 14 个提交已用 subtree 式合并并入主仓库。
> 上面这些修复与坑的来龙去脉，以及"改源码必须重编 qbe"这类注意事项，见
> `tools/cproc-qbe-cc/README-myrisc32.md`。

#### 后端新增操作：16 位读写 / 符号扩展 / 算术右移（`run_c_ops.sh`）

2026-10 给 ISA 补了硬件加载指令（`lbu/lb/lhu/lh/sh`）+ `srai`，QBE 后端
相应从"软件合成"改成"直接发指令"：

| QBE 操作 | 后端生成 | 说明 |
|---|---|---|
| `loadub` / `loadsb` | `lbu` / `lb` | 字节零扩展 / 符号扩展 |
| `loaduh` / `loadsh` | `lhu` / `lh` | 半字零扩展 / 符号扩展 |
| `storeh` | `sh` | 半字写 |
| `sar`（常数 / 变量） | `srai` / `sra` | 算术右移；寄存器移位量也支持 |
| `extsb` / `extsh` | `sextb` / `sexth` | 独立符号扩展指令 |

`run_c_ops.sh` 不是"编过就算"，而是跑整机仿真逐字核对（25 项）：

| 判据 | 期望 |
|---|---|
| `lbu` 读 `0x1234` 的低字节 | `0x00000034`（高字节不能带进来） |
| `lb` 读 `0x80 / 0xFF` | `0xFFFFFF80 / 0xFFFFFFFF` |
| `lh` 读 `0x8000 / 0x7FFF` | `0xFFFF8000 / 0x00007FFF` |
| `lhu` 读 `0xABCD` | `0x0000ABCD` |
| `sh` 写 `0xABCD` 再 `lhu` 读 | `0x0000ABCD` |
| `srai`：`-32 >> {0,1,3,31}` | `FFFFFFE0 / FFFFFFF0 / FFFFFFFC / FFFFFFFF` |
| `100 >> 3` | `0x0000000C` |
| `extsb(0x80)` / `extsh(0x8000)` | `0xFFFFFF80` / `0xFFFF8000` |
| 变量移位 `-32 >> sh(3)` | `0xFFFFFFFC`（R 型 `sra`） |
| `loadsb/lh` 的三种地址形式 | 全局 / 栈槽 / 寄存器都要覆盖 |
| `storeh` 全局后 data 仍被使用 | 返回值不能被合成破坏 |

脚本还会静态检查 SSA 里确实出现 `loadsh/extsh/loadsb/extsb`、汇编里确实出现
`lbu/lb/lhu/lh/sh/srai`（防止 C 被常量折叠成空跑）；`c_ops_probe.c` 里相关
变量必须 `volatile`，否则编译期就折没了。

`run_owner` 为什么必须绕开 CPU：所有权/违规的用例要精确指定"**同一拍**哪个主机
访问哪个设备"，用 CPU 跑程序根本构造不出来。它覆盖 9 组用例：

| 用例 | 验什么 |
|------|--------|
| TC1 | `OWN` 复位 = 0（全 CPU），owner 锁存也全 0 |
| TC2 | 可写位掩码：写 `0xFFFF` 只留下 `0x00DE` |
| TC3 | CPU 撞 DMA 的设备 → 违规，且**设备端口没收到 valid**（没被碰过） |
| TC4 | **违规不能拉停**：被拒的读必须返回 `done=1`/`rdata=0` |
| TC5 | DMA 撞 CPU 的设备 → 违规（`PERR` 的 DMA/设备号标记正确） |
| TC6 | DMA 写归它自己的外设 → 成功，且不产生违规 |
| TC7 | `PERR` 粘滞 + W1C，且**写 `OWN` 不会顺手清 `PERR`** |
| TC8 | block0 / intr_ctrl / dma_ctrl / bus_ctrl 四位**硬连线**恒 CPU |
| TC9 | **owner 锁存**（§7.2）：事务在飞时改 `OWN` 不撕裂那笔事务 |

> TC9 是唯一能抓住 `own_lat` 的用例。它先等 `d1_valid` 真的起来（= 事务在飞）
> 才去改 `OWN`，并额外断言"改 `OWN` 与在飞事务确实重叠"—— 否则这条用例是空跑。

> 拍数是**仿真值**（零延迟模型）。上机后要按 `doc/dma-design.md` §9.5 / P5
> 用**同一份 `.asm`** 在真板上再量一次，才能验证时序余量和判据 B（CPU 零停摆）。

#### PIC：C 工具链生成的是位置无关代码（`run_pic.sh`）

不需要仿真也不需要板子 —— 这是**工具链属性**的测试，纯编译/链接四步：

1. `cproc` + `qbe` 把 `pic_probe.c` 编成汇编
2. 用汇编器 `--pp` 展开伪指令后检查：**不许有**绝对取址（`lla`，或展开后的
   `lui rd, <符号>`）；符号取址必须走 PC 相对（源码里的 `la` 会展开成
   `auipc` + `addi`，直接写 `auipc` 也算）
3. 同一份 `.mo` 用 `--text-base 0x4000` 和 `0x6000` 各链一次
4. 两个镜像**逐字节相同** ← 这就是 PIC 的定义

> ⚠ 第 2 步必须"先展开再查"：2026-10-18（`c1183a0`）起 qbe 后端取符号地址
> 改发 `la` 伪指令，原始汇编里不再出现 `auipc`；直接 grep 原始汇编会把正确的
> PIC 代码误判成失败（2026-11-08 修）。

判据为什么是"逐字节相同"而不是"跑通了"：跑通只能说明在**链接的那个基址**上
算对了。绝对取址的代码换个加载地址照样编得过、链得过，只是运行期悄悄指到老
地方 —— 而北桥对未译码地址是"静默成功"（`done=ready=1`），症状往往不是崩，
是数据不对。逐字节比对**直接**验证"与基址无关"，不用真去换个地址跑。

改动本体在 `tools/cproc-qbe-cc/qbe-1.2/myrisc32/`：

| 位置 | 原来 | 现在 |
|---|---|---|
| `emit.c` 的 `loadaddr()` | `lui rd, sym` + `addi rd, rd, sym`（**绝对**） | 2026-10-06 改成 `auipc`；**2026-10-18（`c1183a0`）起发 `la rd, sym`**（汇编器展开成 auipc+addi，PC 相对） |
| `crt0.s` 跳 `main` | `lui ra, main` + `addi ra, ra, main` + `jalr zero, ra, 0` | 一条 `jal zero, zero, @main` |

`sp` **故意保持绝对**（`lui sp, 0x4` = 0x4000）：栈的位置是内存图的属性，不是
代码位置的属性 —— 载荷在 0x4000 往上长、栈从 0x4000 往下长，两者在加载地址处
相遇；换加载地址时栈不动是对的（那本来就是 loader 该决定的事）。

##### PIC 的边界

**数据段里的符号指针不是 PIC 的**：`char *tbl[] = { "a" }` 这种会被 qbe 核心的
`emitdat()` 发成 `.quad sym` —— **绝对**地址。真实 RISC-V 靠动态装载器搬
`.data.rel.ro` 修它，而我们没有装载器。

由 **汇编器硬拦**（2026-10-06 起）：数据伪指令里写符号会直接报错
（"数据伪指令里不能写符号"），不会静默产 0。本仓库的 myrisc32 C 代码里也没有
这种写法（`boot/main.c` 用的是 `#define` 常量指针，不是全局变量指针）；
`long long` 全局量那种 `.quad <常数>` 是**可以**的。

**`.quad` 静默丢字节的 bug 已经修掉**（同一批改动）：根因是 `parser.c` 对未知的
`.directive` **静默跳过**（连操作数一起），而 lexer 里根本没有 `.quad` ——
于是 `.quad` 一个字节都不发，后面的符号直接顶上来，**布局错乱**而不只是"值是 0"。
现在：

- `.byte` / `.short` / `.word` / `.quad` 都支持（宽度 1/2/4/8，小端，可逗号列表）
- `.balign N` = `.align N`（qbe 的 `emitlnk()` 发的是它，以前也是静默跳过 →
  连对齐都没生效，而 `.quad` 恰恰需要 8 字节对齐）
- **不认识的伪指令一律硬报错**，不再静默跳过 —— 这是"静默丢字节"这一整类的总闸
- `.end` 显式认下来（老测试文件里有），不产生字节也不报错

字节级回归见 `tools/assembler/test/test_runner.sh` 的 `test_data_directives`。

### SDRAM：程序住哪，差多少（`run_sdram_exec.sh`）

SDRAM 是块 8MB 的大 RAM，但**代码能不能也住在里面、住进去要付多少代价**？
这套把**同一份位置无关的二进制**放两个地方各跑一遍：

| case | 取指从哪来 | 数据访问 |
|---|---|---|
| `bram`  | block0（片内 RAM，0x0 起） | SDRAM 窗口 0x0080_1000 起 |
| `sdram` | **SDRAM 窗口 0x0080_0000 起**（block0 里只剩两条指令的跳板） | 同一片窗口 |

三段循环，代码完全一样（`sdram_exec.asm`）：纯 ALU 循环（14 条/轮 × 1000 轮，
只量取指）、写循环（4 条/字 × 256 字）、读循环（同前）。拍数由**自由运行定时器**
夹出来（`t0 = COUNT; 循环; t1 = COUNT`），这个定时器在板上拿 REF_PERIOD 校准过。

实测（2026-10-17，27.0MHz，`-D BUS_PIPE`，带真颗粒模型）：

| 指标 | 住 block0 | 住 SDRAM | 倍率 |
|---|---|---|---|
| 拍/指令（纯 ALU 循环） | 9.07 | **13.16** | 1.45× |
| MIPS（同上） | 2.98 | **2.05** | 0.69× |
| 写 拍/字（4 条/字的循环） | 49.20 | **65.15** | 1.32× |
| 写 MB/s | 2.20 | **1.66** | 0.76× |
| 读 拍/字（4 条/字的循环） | 48.34 | **64.47** | 1.33× |
| 读 MB/s | 2.23 | **1.68** | 0.75× |
| 整程序总拍数 | 152402 | 223390 | 1.47× |
| 颗粒 READ 命令数 | 257 | 16343 | 63.6× |

（脚本每次都重算这张表，行在上面 `==> EXIT 0` 之前。SDRAM 侧多出来的
16343−257 条 READ 就是**每条指令一次取指**；block0 侧只有 257 条 = 数据访问。）

怎么读这张表：

* **取指贵 4.09 拍/条**（9.07 → 13.16）。那 9 拍本来就是微码 + 一次片内总线周转；
  换成 SDRAM 后每次取指都变成一笔真 DRAM 事务（颗粒背靠背读 9.58 拍），代价只多
  4 拍 —— `BUS_PIPE` 把取指和上一条指令的执行重叠掉了大半。
* **一笔数据访问的边际代价 ~12-13 拍/字，与代码住哪无关**：拿"ALU 循环"和
  "写/读循环"的差算 —— 住 block0 时写 12.9 / 读 12.1，住 SDRAM 时写 12.5 /
  读 11.8（后者那个差里还含"取指与数据抢同一个颗粒"的部分）。
* **瓶颈是"每条指令几拍"，不是"访问一次 SDRAM 几拍"**：同一件事用 4 条指令的循环
  做是 2.2 MB/s，用 C 编译器生成的 11 条指令的循环做是 0.70 MB/s（板上实测，
  `devices/sdram/README.md` §7.1）—— 3 倍差距全是代码量，不是存储器。
* **SDRAM 上电那 200us（5415 拍）只付一次**：住 SDRAM 时第一笔取指就撞上它。
  跑完 223390 拍里 217445 拍能被三个窗口解释掉，差 5945 拍 = 上电等待 + 程序头尾。

复现（约 20 秒）：

```bash
bash test-instr/autotest/run_sdram_exec.sh
# 单跑一个 case：vvp build/sdram_exec.vvp +hex=build/sdram_exec_words.hex \
#     +stub=build/sdram_exec_stub_words.hex +case=sdram
```

两道**独立裁判**，防止"数字好看但其实是空跑"：

1. `--text-base 0` 与 `--text-base 0x00800000` 链接出来的**指令字节必须逐字节相同**
   （证明程序位置无关），`cmp` 不过就直接失败；
2. 跑完拿**颗粒模型内部阵列**对拍：code 区（前 1KB）必须和镜像逐字相同（SDRAM 版
   的写循环从 +0x1000 起，就是为了别把自己的代码擦掉）、data 区 256 字必须全是
   `0x1234`，颗粒模型的 `errors` 必须为 0。

⚠ 这套测的是**拍数**（吞吐），不是 fmax —— 时序余量要靠综合/布线，按 AGENTS.md §1
由人跑。另外"拍/指令"依赖指令组合（CPU 是微码机，每条 opcode 长度不同）：
9.07 拍是 `addi`/`bneq` 这种最便宜的组合，带 `sw`/`lw` 的真实循环是 12.1-12.3 拍
（住 block0）。

⚠ 踩过的坑：一开始用 `r15` 当"跑完了"的 marker，而 `r15` 正是 ALU 循环的 12 个
累加器之一 —— 它第 170 轮就路过 `0xAA`，tb 当场收工，结果块全是 0、总拍数只有 2 万。
现在完成信号走**内存哨兵**（0x2030 写 `0xDEADBEEF`）。

### 中断/定时器相关的测试分四类，别混

| 类别 | 文件 | 跑什么 | 结论行 |
|------|------|--------|--------|
| **组件测试** | `intr_ctrl_tb.v`（`make intr_ctrl_tb`） | 只例化 `intr_ctrl`，直接打 `req_*` 握手口；不碰 CPU / 微码 / 汇编 | `INTRCTRL RESULT` |
| **CPU 级测试** | `intr_cpu.asm` + `intr_cpu_tb.v` + `run_intr_cpu.sh` | 整个 SoC + 微码；tb 驱动 `exti`，验中断入口 / `iret_addr` 返回地址 / `isr_running` / **MMIO `0x3E0` 读回被中断的 PC 与改写返回地址** | `INTR_CPU RESULT` |
| **CPU 级·分支后被中断** | `iret_branch.asm` + `iret_branch_tb.v` + `run_iret_branch.sh` | 整个 SoC + 微码；程序在 `0x200` 是 `beq r0,r0,@self` 无限自循环，**每个指令边界的前一拍都是那条分支**，所以中断必然落在"跳转刚生效"那一拍；验 `iret_addr` 的采样时机 | `IRET_BR RESULT` |
| **定时器 CPU 级** | `timer_cpu.asm` + `timer_cpu_tb.v` + `run_timer_cpu.sh` | 整个 SoC + 微码；tb **不驱动 exti**，只让定时器到期，验 MMIO 地址（0xFFFF_EC00/+0x10）、`irq0`/`irq1` 接线、ISR 进入与 `iret` | `TIMER_CPU RESULT` |
| 手动轨迹 | `tbs/cputb-exti.v` + `test-instr/test-intr.asm`（`make test_intr`） | 整个 SoC，`exti` 常高，只打逐拍 PC / 指令，无断言 | 无 |

分界很清楚：**组件测试里根本没有 CPU** —— `iret` 返回地址、中断入口那句硬布线
（`mcode_ctrl_v2.v` 的 `32'h00002003`）、`isr_running` 清零都在 CPU 侧，它一条都覆盖不到；
反过来 **CPU 级测试看不到控制器细节** —— 优先级编码、向量表对齐、
软件触发/清除的按位语义，都在组件测试里。

## 测试内容（19 条 I/R）

**不使用 `sw` / `lw` / 分支** —— 这些指令的微码这次没改，和新的取指公操作交互
会干扰结果（实测 `sw` 之后的乘除法会读到 0）。所以：

- 只用 `addi`（属已改过的指令）+ 19 条被测指令；
- 结果全部留在寄存器里，tb 直接读 `soc.cu.rf.regs[]`；
- 寄存器只有 r1..r15、放不下 19 个结果，故分两批，用 r15 当 marker：
  - Phase A：12 条 → r3..r14，然后 `r15 = 0xAA`
  - Phase B：7 条 → r3..r9，然后 `r15 = 0xBB`
  - tb 见到 `0xAA` 抓第一批、见到 `0xBB` 抓第二批。

输入固定为 `r1 = 10, r2 = 3`：

| # | 指令 | 表达式 | 期望 |
|---|------|--------|------|
| 0 | shli  | 10 << 2 | 40 |
| 1 | srai  | 10 >>> 2 (算术) | 2 |
| 2 | subi  | 10 - 4 | 6 |
| 3 | muliu | 10 * 3 | 30 |
| 4 | diviu | 10 / 3 | 3 |
| 5 | remiu | 10 % 3 | 1 |
| 6 | add   | 10 + 3 | 13 |
| 7 | cmp   | 10 > 3 (有符号) | 1 |
| 8 | and   | 10 & 3 | 2 |
| 9 | or    | 10 \| 3 | 11 |
| 10 | shl  | 10 << 3 | 80 |
| 11 | sra  | 10 >>> 3 (算术) | 1 |
| 12 | sub  | 10 - 3 | 7 |
| 13 | xor  | 10 ^ 3 | 9 |
| 14 | cmpu | 3 < 10 (无符号) | 0xFFFFFFFF |
| 15 | mulu | 10 * 3 | 30 |
| 16 | divu | 10 / 3 | 3 |
| 17 | remu | 10 % 3 | 1 |
| 18 | not  | ~10 | 0xFFFFFFF5 |

## 乘除法单独测试（每条一次）

```bash
bash test-instr/autotest/run_muldiv.sh
```

- `muldiv.asm`：`r1=20, r2=6`，6 条指令各写一个互不覆盖的寄存器（r3..r8），
  同样不写内存、不用分支。
- `muldiv_tb.v`：释放复位后固定跑 3000 拍（`+cycles=` 可覆盖），
  读 `soc.cu.rf.regs[3..8]` 比对。

| # | 指令 | 目标 | 表达式 | 期望 |
|---|------|------|--------|------|
| 0 | muliu | r3 | 20 * 6 | 120 (0x78) |
| 1 | diviu | r4 | 20 / 6 | 3 |
| 2 | remiu | r5 | 20 % 6 | 2 |
| 3 | mulu  | r6 | 20 * 6 | 120 (0x78) |
| 4 | divu  | r7 | 20 / 6 | 3 |
| 5 | remu  | r8 | 20 % 6 | 2 |

判据：`grep '^MULDIV RESULT: PASS' build/muldiv.log`；波形 `build/muldiv.vcd`。

## lui / 访存单独测试（每条一次）

```bash
bash test-instr/autotest/run_mem.sh
```

- `mem.asm`：只用 `addi`/`nop` + 被测的 `lui lw lbu sw sb`，不用分支/跳转。
- `lui/lw/lbu` 结果落寄存器；`sw/sb` 由 tb **直接读内存**验证，不经过 `lw`，
  避免互相掩盖；`lw/lb` 的输入用 `.org 0x200` 预置数据，不依赖 `sw`。

| 指令 | 检查点 | 期望 |
|------|--------|------|
| lui  | r3 | `lui r3,0x000F` → 0x0000F000（imm<<12） |
| lw   | r4 | 读预置字 0x11223344 |
| lbu  | r5 | 读预置字节 0x5A（零扩展） |
| sw   | mem[0x300] | 0x00001234 |
| sb   | mem[0x304] | 0x000000A5 |

判据：`grep '^MEM RESULT: PASS' build/mem.log`；波形 `build/mem.vcd`。

## jal / jalr 单独测试（每条一次）

```bash
bash test-instr/autotest/run_jmp.sh
```

- `jmp.asm`：只用 `addi` + 被测的 `jal`/`jalr`，**不用任何分支指令，也不放 nop**。
- 这两条是"写链接寄存器 + 同时改 PC"，所以既验证**链接地址**，也验证
  **跳转目标**和**能否返回**：目标处用 `jalr r0, <链接寄存器>, 0` 跳回来。
- 地址布局固定写死在 `.org` 里（0x000 / 0x020 / 0x100），tb 里的期望值
  与 asm 顶部的注释表一一对应。
- tb **无论是否跑到 marker 都全量采样**：流程跑飞时超时本身就是证据。

| 检查点 | 寄存器 | 期望 | 含义 |
|--------|--------|------|------|
| jal.link    | r5  | 0x00000008 | `jal r5, r0, @jal_land` 在 0x004，链接 = 0x008 |
| jalr.link   | r9  | 0x00000010 | `jalr r9, r1, 0` 在 0x00C，链接 = 0x010 |
| jal.target  | r11 | 0x000000B1 | 确实跳到了 0x020 |
| jalr.target | r14 | 0x000000B2 | 确实跳到了 0x100 |
| jal.return  | r6  | 0x000000A1 | jal 目标处跳回了 0x008 |
| jalr.return | r10 | 0x000000A2 | jalr 目标处跳回了 0x010 |
| trap ×2     | r12 / r8 | 0x00000000 | 两个陷阱格没被踩到 |
| marker      | r15 | 0x000000AA | 全部跑完 |

判据：`grep '^JMP RESULT: PASS' build/jmp.log`；波形 `build/jmp.vcd`。

## 条件分支单独测试（每条两个方向）

```bash
bash test-instr/autotest/run_br.sh
```

- `br.asm`：6 条分支 `beq bneq bgt blt bge ble`，**每条测两个方向**，
  共 12 个检查点，正好占满 `r3..r14`：
  `.T` = 条件成立**应跳转**，`.N` = 条件不成立**应不跳**。
- 每条只占 1 个寄存器，用**哨兵值**区分三种结局，失败时 tb 直接给结论：
  - 期望值 → 正确
  - `0x00000BAD` → 走错分支（该跳没跳 / 不该跳却跳了）
  - `0x00000000` → 整段被跳过（目标 PC 算错）
- 布局用"探针式"，不需要额外的无条件跳转就能同时挡住两条路径：

  ```
        beq   r1, r2, @T
        addi  rN, r0, 0x0BAD     ← 没跳：错误证据
        jal   r0, r0, @T_e       ← 挡住"错误证据顺延进正确路径"
  @T:   addi  rN, r0, <期望>
  @T_e:
  ```

  `jal` 已经在 `run_jmp.sh` 里单独验证过（9/9），且被测的 6 条分支
  **不参与自己的流程控制**，不会循环论证。
- 操作数刻意只用正数、避开符号问题：`5/5`、`5/6`、`9/5`。

| 检查点 | 寄存器 | 期望 | 条件 |
|--------|--------|------|------|
| beq.T  | r3  | 0x0A1 | `5 == 5` 应跳 |
| beq.N  | r4  | 0x0A2 | `5 == 6` 不应跳 |
| bneq.T | r5  | 0x0B1 | `5 != 6` 应跳 |
| bneq.N | r6  | 0x0B2 | `5 == 5` 不应跳 |
| bgt.T  | r7  | 0x0C1 | `9 > 5` 应跳 |
| bgt.N  | r8  | 0x0C2 | `5 > 9` 不应跳 |
| blt.T  | r9  | 0x0D1 | `5 < 9` 应跳 |
| blt.N  | r10 | 0x0D2 | `9 < 5` 不应跳 |
| bge.T  | r11 | 0x0E1 | `9 >= 5` 应跳 |
| bge.N  | r12 | 0x0E2 | `5 >= 9` 不应跳 |
| ble.T  | r13 | 0x0F1 | `5 <= 9` 应跳 |
| ble.N  | r14 | 0x0F2 | `9 <= 5` 不应跳 |

判据：`grep '^BR RESULT: PASS' build/br.log`；波形 `build/br.vcd`
（额外导出了 `pc_branch_en` / `pc_branch_type` / `pc_branch` /
`branch_happen` / `dtmp0`，调分支时最有用）。

## 中断（CPU 级）单独测试（`run_intr_cpu.sh`）

`intr_cpu.asm` + `intr_cpu_tb.v`。被测的是 **CPU 侧**这条链路：

* **进入**：`mcode_ctrl_v2.v` 里那句硬布线的 `interrupt_pending -> ctrl_signal = 32'h00002003`
  （写微码源 `00-0-interrupted-ifetch` 是同一件事，但它被 `mcode_packer.py` 的
  `EXCLUDE` 排除了，**不参与打包**；改微码源对行为没有任何影响，要改得改 RTL）；
* **返回**：`50-iret` 微码 + `cpu_2bus_ver.v` 的 `iret_addr` / `isr_running` /
  `iret_pending`。

和其它套不同，这里由 **tb 主动制造中断**：`intr_ctrl` 的 `irq_lines[4:0]` 就是
SoC 的 `exti[4:0]`，tb 直接驱动 `exti` 即可，不走"软件触发中断"那条路
（`intr_ctrl.v` 里 `irqs` 被两个 `always@(posedge ~clk)` 块写，软件触发有竞争风险）。

### tb 与程序的握手（不猜 PC 数值，改布局不用改 tb）

| 内存字 | 含义 |
|--------|------|
| `mem[0x3F0] = 1` | 主程序已配好 intr_ctrl → tb 拉高 `exti[0]`，制造第一次中断（exti[0]=INT0=**irq2** → ISR0 @0x280） |
| `mem[0x3F4] = 1` | 主程序已跑完编号序列 → tb 拉高 `exti[1]`，制造第二次中断（exti[1]=INT1=**irq3** → ISR1 @0x2B0） |
| `mem[0x3F8]` | ISR1 写的独立证据字 0xBB |
| `mem[0x3FC]` | ISR0 写的独立证据字 0xAA（**不占日志**，见下） |

### 判据：日志里编号序列必须完整且每个一次

主程序先把 9 个编号预置到 `r1..r7/r12/r13`，再做 9 组

```
sw   rN, 0(r10)        # 第 N 个编号追加进日志
addi r10, r10, 4       # 日志指针 +4
```

中断会插在这 18 条里的任意一条**之前**（那条还没执行），`iret` 必须回到它重跑。
所以每个"组内指令"被跳过/重跑，都会破坏序列：

| 故障 | 日志表现 | 命中的检查 |
|------|----------|-----------|
| `iret` 返回 **+4**（跳过一条） | 跳过 `sw` → 该编号缺失；跳过 `addi` → 下一组覆盖本格，也缺一个编号 | `ret-seqn`（跳过 `sw` 时也命中 `ret-wr-cnt`） |
| `iret` 返回 **-4**（重跑一条） | 重跑 `sw` 是幂等的（同值同址看不出来），但总线上**多一次写事务** | `ret-wr-cnt` |
| 入口地址没送进 pc | pc 到不了 0x280，`mem[0x3FC] != 0xAA` | `intr-taken`、`intr-entry` |

`ret-wr-cnt` 数的是"数据区 `0x300..0x3FF` 的写事务条数"（`req_valid && req_we`
的上升沿），期望 `NID + 5 = 14`：9 个编号 + 结束符 + flag0 + flag1 +
ISR0 证据字 + ISR1 证据字。它是唯一能抓住"重跑 `sw`"的判据。

> ⚠ **日志只由主程序写**（2026-10-05 修）。原先 ISR0 是继续用主程序的 `r10`
> 往日志里插 0xAA 的，那是个竞争：一组是 `sw`/`addi` 两条，而中断只在指令
> 边界被接受 —— 完全可能落在这一组的两条**之间**。此时 `r10` 还指着主程序
> 刚写过的格子，ISR0 就把它覆盖掉、再由 ISR0 的 `addi` 推进指针，于是主程序
> 那条编号永久丢失、日志里还多出一个空洞。
> 实测就是这样：主程序 0x58 的 `sw r1` 已把 1 写进 0x300，中断在随后的边界
> 被接受、`iret_addr=0x5C` **完全正确**（0x5C 正是 0x58 的下一条），但 ISR0
> 把 0x300 改成了 0xAA —— 日志成 `AA, 0, 2, 3, …`。
> 现在 ISR0 写独立的 `0x3FC`，`r10` 只有主程序碰，竞争消失。
> 上面那两个"±4 故障"照样抓得住 —— `+4` 会让某个编号缺失（`ret-seqn` FAIL），
> `-4` 重跑 `sw` 是多一次写事务（`ret-wr-cnt` FAIL）。
> 同一类"采样滞后一拍"在**捕获侧**的负例对照见 `run_iret_branch.sh`：
> 把 `cpu_pc` 在 CPU 里先打一拍再给 `intr_ctrl` → `iret_branch` 立刻回到
> 2/4 FAIL（`iret_addr=0x204`，fall-through 被执行）。

9 项检查：

| 检查 | 期望 |
|------|------|
| `intr-taken` | `mem[0x3FC] == 0xAA`（中断被进入、ISR0 执行了） |
| `intr-entry` | `pc_pointing` 到达过 0x280（配置的 `isr_entry`） |
| `ret-seqn` | 日志有结束符 0x7FF，且恰好是 1..9 |
| `ret-once` | 1..9 没有编号重复 |
| `ret-wr-cnt` | 数据区（低位 RAM）写事务 = 16 次 |
| `ret-marker` | `r15 == 0xAA`（第二次中断返回后主流程走到末尾） |
| `intr2-taken` | `mem[0x3F8] == 0xBB`（`iret` 之后还能再次进入中断 → `isr_running` 清零了） |
| `iret-read` | ISR0 用 `lw 0x3E0` 读到的值 == tb 独立观测到的"接受那一拍 PC"（软件能读回被中断的 PC） |
| `iret-redir` | `mem[0x3DC] == 0xCC`（ISR1 写 `0x3E0` 之后 `iret` 真的落到 `landing`） |

> `ret-seqn` / `ret-once` / `ret-wr-cnt` 在**中断根本没进去**时会"空过"
> （日志本来就完整）。所以 `intr-taken` 是它们的前提；套件结论看 `INTR_CPU RESULT` 那一行。

### 中断返回地址（`iret_addr`）：寄存器在 `intr_ctrl`，MMIO `0x3E0` 可读可写

`iret_addr` 的**本体在 `intr_ctrl.v`**（2026-10-05 从 `cpu_2bus_ver.v` 搬过来），
CPU 只是借用一个输入；MMIO `0x3E0` 可读可写。它补上了抢占式多线程缺的那两块：

```asm
isr:
        lw    r1, 0x3E0(r9)     ; ① 读被中断的 PC -> 存进当前线程的 TCB
        ... 保存本线程其余寄存器 ...
        ... 调度器选下一个线程，恢复它的寄存器 ...
        lw    r2, [TCB_B+0]
        sw    r2, 0x3E0(r9)     ; ② 换返回地址 = 下一个线程的 PC
        iret                    ; ③ 一跳切过去，顺带清 isr_running、重开中断
```

**不需要新 opcode、不需要改微码** —— `iret` 微码（`50-iret` = `0x00002002`）
一个字节都没动，只是 `bus_sel=2` 的来源换成了 `intr_ctrl` 的输出。

上面 `iret-read` / `iret-redir` 两项就是端到端验 ①②③：

- `iret-read` 不信任何写死的 PC —— tb 从 **CPU 的 PC 总线**独立抓"接受中断那一拍
  的 `pc_pointing`"，再和 ISR 通过 MMIO 读到的值对拍；
- `iret-redir` 让 ISR1 把 `0x3E0` 改成 `0x200`（`landing`）。重定向生效才会执行
  到 `landing` 并写下 `0xCC`；没生效的话 `iret` 正常返回 `wait2`，那格保持 0。

⚠ 硬件捕获与软件写**同一拍不可能撞**：捕获要求 CPU 的 `mc_mpc==0`（正在取指），
而软件写 `0x3E0` 是在执行 `sw`（`mc_mpc != 0`）；且捕获蕴含 `!isr_running`，
ISR 期间根本不会再捕获。优先级仍写死为"捕获优先"（`intr_ctrl_tb` 的 `addr-prio` 锁住）。

判据：`grep '^INTR_CPU RESULT: PASS' build/intr_cpu.log`；波形 `build/intr_cpu.vcd`
（额外导出了 `intr` / `isr_entry` / `interrupt_pending` / `isr_running` /
`iret_addr` / `nb_irq_lines` / `ic.irqs` / `ic.isr_en` / `ic.isr_global_en`，
以及程序里的 `exti`）。

> 另有一套**手动轨迹**用的老平台，和这套并存、互不冲突：
> `tbs/cputb-exti.v` + `test-instr/test-intr.asm`，用 `make test_intr` 编译
> （程序要先汇编到 `/tmp/main.hex`；`make test_intr` 会用 `hex2words.py` 把它转成
> 字级 hex，再让宽 RAM 从 `/tmp/main_words.hex` 载入 —— 即 `-D sim -D RAM_INIT`）。
> 它把 `exti` 硬接成常高、只打每拍的 `pc_pointing` / `instr`，没有断言和退出码，
> 适合盯波形；好处是 ISR 向量放在 **0x1918** 的远地址，正好压一下向量表的远址路径。
> 要自动判据就用上面的 `run_intr_cpu.sh`。

> 中断控制器**本身**（不经过 CPU）另有一套单元测试：
> `make intr_ctrl_tb`（`test-instr/autotest/intr_ctrl_tb.v`，只编译 `rtl-design/intr_ctrl.v`，
> 结论行 `INTRCTRL RESULT: PASS/FAIL`，退出码 0/1）。
> 它直接驱动 `intr_ctrl` 的 `req_*` 握手口，覆盖寄存器回环、使能门控、
> 优先级编码、向量表对齐、电平触发、上跳沿触发、软件触发(0x10) 与清除(0x0c)，
> 共 20 项。当前结果：**20/20 PASS**（曾经差 3 项，`intr_ctrl.v` 修好之后已全绿）。

### 用变更测试验证过这套判据

改 RTL 里一行再跑 `intr_cpu_tb`，确认判据真的抓得住（不是空过）：

| 注入的故障 | 结果 |
|------------|------|
| `iret_addr <= pc_pointing + 4` | `ret-seqn` + `ret-wr-cnt` FAIL（5/7） |
| `iret_addr <= pc_pointing - 4` | `ret-wr-cnt` FAIL（6/7） |
| 中断入口去掉 `pc_branch_en`（`32'h00002003 -> 32'h00000003`） | 5/7 FAIL（含 `intr-taken` / `intr-entry`） |
| `iret_pending` 恒为假（`isr_running` 永不清零） | 3/7 FAIL（含 `intr2-taken`） |

## 定时器（CPU 级）单独测试（`run_timer_cpu.sh`）

定时器是**两个通道共用一个设备端口**（`devices/timers/hsbus_timer_pair.v`，
基址 `0xFFFF_EC00`，通道 1 在 `+0x10`），所以这套要同时证明两件事：**地址选通道
对不对**、以及**两个通道的 irq 是不是分别接到了机器的 `irq0` / `irq1`**。

- 程序 `timer_cpu.asm`：配好 `intr_ctrl` 的 `isr_addr[0]/[1]`，把两个通道都设成
  "单次 + 允许中断"（`LOAD0=20`、`LOAD1=120`，通道 1 明显晚一些），然后等两个 ISR。
  ISR 里**两步 ack 都不能少**，顺序也不能反：先清定时器的到期标志（W1C，把电平
  撤下去），再清 `intr_ctrl` 的挂起位（写 `0x0C`）。少第二步就会 `iret` 之后立刻
  重入同一个中断 —— 第一次写这个用例就是这么红的（现象是 `ic.irqs` 一直挂着、
  CPU 在 ISR 里打转）。
- tb **故意不驱动 `exti`（恒 0）**：2026-11 起 `irq_map.v` 一位一个源
  （`irq0 = timer0_irq`、`irq1 = timer1_irq`，不再与 exti 线或），不驱动 `exti`
  还能收到中断，才说明定时器那一侧真的接上了。
- 中断阶段 8 项判据：两个通道的 `LOAD` 读回（证明 `0xFFFF_EC04` / `0xFFFF_EC14`
  分别落到通道 0/1，即 `addr[4]` 的通道选择位对）、两个 ISR 的证据字、
  `nb_irq_lines[0]` / `[1]` 曾经拉高、单次到期后 `EN` 自动清零且 W1C 生效、
  以及 `r15` marker（两个中断都进入并且 `iret` 正确返回）。

### 计数阶段：`gpio[0] -> IDR -> 反相 -> 定时器`

**计数输入从哪来**（`soc_v2.v`）：`cnt_in0 <- ~idr[0]`、`cnt_in1 <- ~idr[1]`，即取
GPIO 的 **IDR**（引脚真实电平、且已两级同步）而不是 ODR（那是"我打算驱什么"），
再**反相一次** —— 因为板上这几根脚是弱上拉的，空闲为高，反相后"空闲 = 0、
来事件才变 1"才符合直觉。`gpio_reg.v` 为此加了 `idr_out` 镜像输出（照 `odr_out`
的样子，免得上层去掏子模块内部）。

数**哪条沿**由软件定（`CTRL.EDGE`），硬件只把极性摆正：

| 配置 | 定时器看到的边沿 | 数的是引脚上的 |
|---|---|---|
| `EDGE=0` | `~idr` 上升 | **拉低/按下**那一下 |
| `EDGE=1` | `~idr` 下降 | **释放/松开**那一下 |

⚠ 一个**完整**的"拉低再释放"脉冲在两种配置下都只算 1 个数 —— 只测完整脉冲，
等于没测极性。所以本用例故意在第 6 个事件上**按住不放**：按住期间计数必须不动，
松开才 +1，这才把"反相 + 哪条沿"钉死。本用例按需求配的是 `EDGE=1`。

软件顺序**必须**是"先写 `ODR` 位 = 1 释放引脚，再使能计数器"：反过来，"释放"
那一下本身就是一个下降沿（`~idr` 1→0）会被多算一个数。

- 计数阶段 4 项判据：`CTRL.SRC==1`（确实切成计数器）、按住期间计数不增、
  松开 +1、以及程序自己经 MMIO 读回的 `COUNT` 与 tb 观测一致。
- tb 侧要**给 `pullup`** 并模拟"外部驱动"：那个 `pullup` 代表**板外**必须提供的
  高电平（两份 `.cst` 都刻意不使能内部上拉，理由见文件注释）。不给它，软件释放
  引脚后引脚悬空、IDR 读到 `z`，计数器既数不清也没法判极性。

定时器**本身的语义**（周期、单次、W1C、计数器模式、两通道隔离）不在这里测，
在设备旁边：`make timer_tb`（24 项）与 `make timer_pair_tb`（12 项）。

## 当前结果

| 测试 | 结果 |
|------|------|
| `run.sh`（19 条 I/R） | **19/19 PASS** |
| `run_muldiv.sh`（6 条乘除） | **6/6 PASS** |
| `run_mem.sh`（lui/lw/lbu/sw/sb） | **5/5 PASS** |
| `run_jmp.sh`（jal/jalr） | **9/9 PASS** |
| `run_br.sh`（6 条条件分支 × 2 方向） | **12/12 PASS** |
| `run_intr_cpu.sh`（中断进入 + iret 返回 + iret_addr 读写） | **9/9 PASS** |
| `run_iret_branch.sh`（分支生效后被中断：iret_addr 采样时机） | **4/4 PASS** |
| `run_timer_cpu.sh`（定时器 MMIO + irq0/irq1 + gpio 计数输入，整机级） | **12/12 PASS** |
| `run_ramwin.sh`（宽 RAM + 适配器 vs 旧 hsb_ram） | **339/339 PASS** |
| `run_dma.sh`（DMA 控制器组件级） | **54/54 PASS** |
| `run_dma_vs_cpu.sh`（CPU 搬 RAM->GPIO 拍数基线） | **4/4 PASS**（54.00 拍/样本，DMA 6.00 → **9.00x**） |
| `run_owner.sh`（北桥所有权 + 违规通道，11 个设备端口） | **36/36 PASS** |
| `run_dma_e2e.sh`（CPU 程序真的用 DMA，整机级，汇编版） | **20/20 PASS** |
| `run_dma_c.sh`（同上，**C 版**；结果字与汇编版逐项一致） | **20/20 PASS** |
| `run_uart.sh`（uart_dev 组件级：FIFO/环回/tx_empty 语义） | **29/29 PASS** |
| `run_uart_irq.sh`（整机级：TX 水位 -> irq5 -> ISR -> iret，不重入） | **8/8 PASS** |

> 2026-10-05：`run_intr_cpu.sh` 曾经掉到 6/7（`ret-seqn` FAIL），**不是 RTL 的错**，
> 是测试程序自己的竞争 —— ISR0 和主程序共用日志指针 `r10`。详见本文前面
> 「判据：日志里编号序列必须完整且每个一次」那节的 ⚠ 说明。

### 修过的问题：多拍指令必须「等待字 + 占位字」

乘除这类带 `mc_wait_alu_done` 的多拍指令，`i_exec`/`r_exec` 去掉 `mctl_nrst` 后
**必须写成两个字**：

```
mctl_nrst & `i_exec` & `alu_op_mulul` & `mc_wait_alu_done`;   # 等待字：nrst=1，卡住等 done
`do_nothing`                                                   # 占位字：nrst=0，让 mpc 归零
```

（`do_nothing` 定义在 `rules/macro_def.h`，展开是 `` `alu_op_add` ``。）

原因：`mcode_ctrl_v2.v` 的 mpc 更新是 `if(rst || !nrst) mpc <= 0; ...`，
`!nrst` 优先级最高。

- 只写 1 个字且不带 `mctl_nrst`：刚启动就复位 mpc，把运算中的 0 写进寄存器。
- 只写 1 个字且带 `mctl_nrst`：`nrst=1` 时控制器不会归零，`done` 后只会 `mpc+1`
  （例如 muliu 在 0xB → 0xC），窜进相邻指令的微码。
- 「等待字 + 占位字」：等待字在 `done` 那拍已经用 `rf_we` 写回正确结果，
  占位字只需是一个非零、`nrst=0` 的字，把 mpc 拉回 0 即可（`do_nothing` 就是，
  它不设 `rf_we`，不会写坏寄存器）。

受影响的 6 个文件：`06-muliu` `07-diviu` `08-remiu` `1B-mulu` `1C-divu` `1D-remu`。

> 提示：将来给 `lw`/`lbu`/`sw`/`sb`/分支/jal 等（各自 `end_instruct` 收尾的指令）
> 做同样的改造时，也要注意它们是否还有多拍等待、终止字是否会把 pc 多加一次。

### 访存指令的收尾（已修）

`lw`/`lbu` 的最后是「写寄存器」单拍动作，去掉 `mctl_nrst` 直接当终止字即可。

`sw`/`sb` 不同：store 字要等 `mc_wait_req_done`，必须**保留 `mctl_nrst`**，
再补一个占位终止字：

```
mctl_nrst & `mc_wait_req_ready`
mctl_nrst & `calc_data_offset_rdr`
mctl_nrst & `alu_op_nop` & `abus_sel_dtmp0` & `bbus_sel_rd2` & `mem_store` & req_valid & `mc_wait_req_done` & `req_byen_dword`
`do_nothing`   // 占位终止字（必须非空！）
```

踩过的两个坑：

1. **store 字去掉 `mctl_nrst`**：控制器一拍就复位、`req_valid` 撤销，hsb_ram 的
   4 拍字节写只完成 byte0 → 存 `0x1234` 只得到 `0x34`（`sb` 只要 byte0，
   会侥幸通过，所以光看 sb 发现不了）。
2. **占位字用 `` `alu_op_nop` ``**（展开是空串）：整行被 mapper 当空行丢掉，
   等于没有终止字 → store 字 `done` 后 `mpc+1` 窜进相邻指令的块
   （探针实测：sw 跑完又执行了一遍 sb 和 iret 的微码）。占位字必须**非空**，
   统一用 `rules/macro_def.h` 里的 `` `do_nothing` ``（展开是 `` `alu_op_add` ``，
   bit8=1、`nrst=0`），它不设 `rf_we`，不会写坏寄存器。

### jal / jalr 的收尾（已修）

**根因 1：链接地址取了已经 +4 过的 pc。**
`pc+4` 已经搬进取指公操作（`00-0-ifetch-public-operate-nop` 的 b4），
所以指令体开始执行时 `pc_pointing` **已经是"本条指令地址 + 4"**。而
`20-jalr` / `2F-jal` 的第 1 个字原先还在拿 `pc_pointing` 加 4 算链接地址：

```
mctl_nrst & `alu_op_add` & `abus_sel_pc` & `bbus_sel_4` & dtmp_we;
```

于是链接 = (addr+4)+4 = addr+8，`jal` 的目标也多算了 4。

修法：改用"本条指令地址" `past_pc`（`cpu_2bus_ver.v` 里在 `mc_mpc == 3`
时锁存，总线号 13，宏 `abus_sel_past_pc` / `bbus_sel_past_pc` 已补在
`rules/mux_macros.h`）。最终两个字都改成了「ALU 结果直接写 rd」，省掉 dtmp：

```
20-jalr:  mctl_nrst & `alu_op_nop` & `abus_sel_pc` & rf_we;                    // 链接 = pc = addr+4
          `alu_op_add` & `abus_sel_rd1` & `bbus_sel_simm32` & `imm_use_rs2` & pc_branch_en & `pc_branch_j`;

2F-jal:   mctl_nrst & `alu_op_add` & `abus_sel_past_pc` & `bbus_sel_4` & rf_we;  // 链接 = past_pc+4
          mctl_nrst & `alu_op_add` & `abus_sel_past_pc` & `bbus_sel_simm32` & ... & pc_branch_en;
          `alu_op_add` & `abus_sel_pc` & `bbus_sel_rd1` & ... & pc_branch_en;      // pc += rs1
```

- `20-jalr` 第 1 字用 `abus_sel_pc` 就够（此刻 pc 正好 = addr+4），不必用 `past_pc`。
- `20-jalr` 第 2 字是**绝对**跳转 `pc = rs1 + simm32`，与 pc 当时取值无关。
- `2F-jal` 第 3 字是在第 2 字写好的 pc 上累加，`rs1 = r0` 时为 0，语义正好是
  `past_pc + simm32 + rs1`。

**坑 1：`alu_op_nop` 是"直通"，不是"输出 0"。**
写完 `mctl_nrst & `alu_op_nop` & `abus_sel_past_pc` & rf_we;` 会得到 `past_pc`
本身（`alu.v:104  OP_NOP: get_result = p1;`），少 `+4`。实测 `r5 = 0x00000004`
（应为 `0x008`），`jal_land` 里的 `jalr r0, r5, 0` 于是跳回 0x004，
形成 0x004 ↔ 0x020 死循环。

**根因 2：`20-jalr` 最后一拍还带着 `mctl_nrst`。**
把 jalr 从 3 个字压成 2 个字时，分支字同时成了最后一个字，但仍然写了
`mctl_nrst &`：

```
@020  04800004   <- 字0：mctl_nrst + rf_we + abus_sel_pc
      04002168   <- 字1：bit26(mctl_nrst) = 1  ⟹ mpc 不归零
```

`mcode_ctrl_v2.v` 里 `if(rst || !nrst) mpc <= 0`，`!nrst` 优先级最高：
最后一拍带 `mctl_nrst` 就意味着 mpc 继续 `+1`，**窜进相邻指令（beq，entry 0x022）
的微码里执行**。那些字带着 `pc_branch_en + alu_op_add`，把 pc 从 0x100 拱到
0x104，`jalr` 于是"跳到了目标 +4"。探针实测的动态流是
`0x00C(jalr) → 0x104`，而不是 `0x100`。

修法就是**把最后一拍的 `mctl_nrst &` 去掉**（去掉后实测 `04002168` → `00002168`，
分支照常生效：探针 `n=104 mpc=33 ctrl=0x00002168` → `n=105 mpc=0 pc=0x00000004`）。
这也是本仓库的通用约定：**每个指令块的最后一个字都不能带 `mctl_nrst`**。

（`past_pc` 由 `9c03785` 引入时已在 `cpu_2bus_ver.v` 的 bus mux 里加了 case 13，
只是当时还没有对应的宏。）

### 条件分支的收尾（已修，3 拍）

6 条分支原本整套用着旧机制，`run_br.sh` 一跑就 **0/12**，12 项全部是
`got=0x00000000`（"整段被跳过"）。两处各错 4 字节：

| 拍 | 原来 | 问题 |
|----|------|------|
| 第 1 拍 `calc_pc_rel_offset` | `` `alu_op_add` & `abus_sel_pc` & `bbus_sel_simm32` & dtmp_we `` | pc 已 +4 ⟹ 目标 = addr+4+simm，**多 4** |
| 第 2 拍 `preset_fallthrough` | `` mctl_nrst & `alu_op_add` & `abus_sel_pc` & `bbus_sel_4` & ... `` | pc 已经就是顺序地址，**又 +4** |

第 1 拍改用 `past_pc`（`macro_def.h` 一行）：

```c
// 分支目标：本条指令地址 + 偏移（原来是已 +4 的 pc + 偏移）
#define calc_pc_rel_offset "`alu_op_add` & `abus_sel_past_pc` & `bbus_sel_simm32` & dtmp_we"
```

第 2 拍那个 `preset_fallthrough` 干脆**整个删掉** —— pc 现在已经是顺序执行
地址（取指公操作里已 +4），这一拍没有任何事可做，留着纯属浪费一个周期。
删掉后分支从 4 拍变 3 拍，微码总量 **78 → 72 words**（6 条 × 1 拍）。

现在 6 条分支除了 `pc_branch_*` 之外完全同构：

```
//pc = rs1 <op> rs2 ? pc + 4 : pc + offset
//计算分支目标
mctl_nrst & `calc_pc_rel_offset` & `imm_use_rdr`
//分支1 激活信号
mctl_nrst & `branch_cmp` & `pc_branch_<xxx>`
//进行分支
`branch_cmp` & `pc_branch_<xxx>`
```

后面两拍 `branch_cmp` 的双拍时序**必须保留**：第 2 拍把 `pc_branch_en` 拉高，
让 `branch_happen` 在 posedge 锁存；第 3 拍才用 `dtmp0` 落 PC。
末拍照例不带 `mctl_nrst`（见上面 jalr 那条约定）。

对比：修之前 12 项全 0；改完 12/12 PASS。

> 遗留：`preset_fallthrough` 宏现在**没有任何使用者**（`grep` 只剩它自己的
> 定义）。留着容易误用 —— 它的名字暗示"预置顺序地址"，展开却是空操作。
> 建议直接删掉。

## 波形

```bash
gtkwave test-instr/autotest/build/autotest.vcd    # 19 条
gtkwave test-instr/autotest/build/muldiv.vcd      # 乘除
gtkwave test-instr/autotest/build/mem.vcd         # lui/访存
gtkwave test-instr/autotest/build/jmp.vcd         # jal/jalr
gtkwave test-instr/autotest/build/br.vcd          # 条件分支
```

只导关键信号，**故意不含 64KB SRAM 和微码 BRAM**（否则 VCD 会非常大）：

| 分组 | 信号 |
|------|------|
| 取指/控制 | `pc_pointing` `mc_mpc` `mc_opcode` `mc_ctrl_signal` |
| IR/译码 | `ir_instruct_out` `id_opcode` |
| ALU | `alu_operate` `alu_done` `alu_res_comb` `au.result` |
| 寄存器堆写口 | `rf.we` `rf.wa` `rf.wd` |
| 总线 | `req_valid` `req_we` `req_addr` `req_wdata` `req_byte_en` `req_ready` `req_done` |

排查多拍指令时最有用的是 `mc_mpc` + `alu_done` + `rf.we/wa/wd`。

## 加/改用例

- 19 条那套：`test_ir.asm` 里改结果寄存器与 marker，`tb.v` 里 `expected[]`/`names[]`
  按序号一一对应改；注意 Phase A 是 r3..r14（12 个）、Phase B 是 r3..r9。
  新增条数超过寄存器容量时要相应调整分批/`localparam N`/`NPHA`。
- 乘除那套：改 `muldiv.asm` 的目标寄存器与 `muldiv_tb.v` 的 `expected[]`。
- jal/jalr 那套：地址布局写在 `jmp.asm` 顶部的注释表里，改布局要同步改
  `jmp_tb.v` 的 `JAL_LINK_ADDR`/`JALR_LINK_ADDR` 和 `chk(...)` 的期望值。
  `jal` 的标签回填是 `S - P`（目标 - 本条指令地址，不带 -4），这点由汇编器实测确认。
- 条件分支那套：`br.asm` 12 个检查点顺序对应 `r3..r14`，所以 `br_tb.v` 里
  `expected[]`/`names[]` 只要按序号改；`SENT`（哨兵值 `0x00000BAD`）改名要
  和 asm 里所有"错误证据"的写入值一起改。

## 实现要点

- **预装镜像**：tb 先在 `#1` 把 **block0**（16K = 4096 字）清零，再
  `$readmemh(<build>/xxx.hex, soc.mem.ram.mem)`。
  - `soc.mem` 是 **block0**（`ram_win_adapter #(.AW(12), .INIT(1))`），所以
    清零与 `$readmemh` **只覆盖低 16K**。data1-4（各 8K，2026-10-17 由 4K 加深）
    是另外四个例化。
    ⚠ **访问 0x4000 以上必须按块分派**（见各 tb 的 `memw()`）：直接写
    `soc.mem.ram.mem[偏移]` 会越界读到 x，而不是报错。
  - 即使 `/tmp/main.hex` 有旧镜像也不会混进来；**本测试不写 `/tmp/main.hex`**。
- **`vvp` 必须从仓库根执行**：`mcode_ctrl_v2.v` 用相对路径
  `./data/mcode_init.hex` 和 `./data/oem.hex` 载入微码。`run*.sh` 已 `cd "$ROOT"`。
- **编译开关**（各套件按需给，**不是统一的**）：

  | 开关 | 作用 | 谁在用 |
  |---|---|---|
  | `-D test` | `regf` 可复位、`mcode_ctrl_v2` 暴露 `mc.step`（tb 靠它判指令边界） | 跑 CPU 的套件：`run.sh` / `run_mem` / `run_br` / `run_jmp` / `run_muldiv` / `run_intr_cpu` / `run_dma_vs_cpu` |
  | `-D sim` | 宽 RAM 在 `initial` 里清零（否则没写过的字读到 x） | 组件级套件 `run_dma` / `run_owner`，以及板级仿真 |
  | `-D USE_MULDIV` | 打开 ALU 的乘除法单元（否则乘除恒 0，会误判） | `run.sh` |
  | `-D RAM_INIT` | 宽 RAM 从 `/tmp/main_words.hex` 载入程序。⚠ 新内存图下**只有 block0 的例化带 `.INIT(1)`**，data1-4 保持空 | 板级构建、`make jal-tb` |

- **汇编器会自动重编**：`tools/assembler/bin/` 不进版本库，而且**源码改动会改变
  它接受的语言**（`lexer.c` 修过之后 `-0x800` 这种负十六进制字面量才可用，新内存图
  的程序全靠它）。所以每个用汇编器的 `run*.sh` 在汇编前无条件
  `make -s -C "$ROOT/tools/assembler"` 一次 —— 已是最新时几乎零开销。
- **源文件清单有三处，加 RTL 文件时都要改**：根 `Makefile` 的 `rtl_srcs`、
  各 `run*.sh` 里的 `RTL_FILES`、（板级构建直接复用 `rtl_srcs`）。漏了会在
  elaboration 阶段报 `Unknown module type`。
