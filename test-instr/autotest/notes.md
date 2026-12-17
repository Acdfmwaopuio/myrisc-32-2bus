# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `test-instr/autotest/auipc.asm`

### 原第 1–44 行

> auipc.asm -- 【auipc 取的是本条指令的地址，不是下一条】（配合 auipc_tb.v）
>
> 被测对象：tools/mcode_processor/mcode_srcs/09-auipc
>
> `alu_op_add` & `abus_sel_past_pc` & `bbus_sel_uimm32` & rf_we
>
> ── 第一组：立即数形式，盯 `abus_sel_past_pc` ──────────────────────────
> 换成 `abus_sel_pc`（bus 4 = pc_pointing = **下一条**取指地址）编译也能过、
> 大部分程序也看不出问题 —— 但每一条 auipc 都会偏 4 字节。所以判据特意放在
> **非零地址**上，并且三个值互相印证：
>
> 地址      指令                 期望 rd            用错 bus 4 会得到
> 0x40      auipc r5, 0          0x00000040         0x00000044
> 0x44      auipc r6, 0          0x00000044         0x00000048
> 0x48      auipc r7, 0xFFFFF    0xFFFFF048         0xFFFFF04C
>
> 第三条取 0xFFFFF 是验证"负偏移靠 32 位加回绕表达"而不是靠符号扩展。
> uimm32 = {instruct[31:12], 12'h0} 是**零扩展**的，所以
> 0xFFFFF -> 0xFFFFF000，加到 0x48 上 = 0xFFFFF048（即 0x48 - 4096）。
>
> 为什么不用 0x00 开头：CPU 复位后 PC=0，而寄存器堆复位后全是 0 ——
> "r5 == 0" 分不清"auipc 算对了"和"这条指令压根没执行"。
> 所以先跳到 0x40，让三个期望值全是非平凡数。
>
> ── 第二组：PC 相对取符号地址（auipc + addi 一对）────────────────────
> auipc rN, @sym          # REL_PCREL_HI20：高 20 位
> addi  rN, rN, @sym      # REL_PCREL_LO12：低 12 位，**必须紧挨着上一行**
> 两条合起来 rd 正好等于 sym 的地址。两对分别测正、负位移：
>
> @0x58  auipc r8, @target   target = 0x800，D = +0x7A8（跨 4KB 页边界）
> @0x64  auipc r9, @symref   symref = 0x58， D = -12   （往回指，负位移）
>
> ⚠ 低位那条必须紧跟 auipc —— ldcore 会回看前 4 字节的 opcode 硬校验。
> 把它们拆开、或者 `addi` 前面不是 auipc，链接期直接报错（见
> tools/assembler/test/test_runner.sh 的 test_auipc）。
>
> 期望值（必须与 auipc_tb.v 一致）：
> check1 addr-of-auipc   mem[0x100] = 0x00000040
> check2 neighbour       mem[0x104] = 0x00000044
> check3 negative-imm    mem[0x108] = 0xFFFFF048
> check4 pcrel-forward   mem[0x10C] = 0x00000800  (target，正位移)
> check5 pcrel-backward  mem[0x110] = 0x00000058  (symref，负位移)

## `test-instr/autotest/auipc_tb.v`

### 原第 1–30 行

> auipc_tb.v -- 【auipc 取的是本条指令的地址】（配合 auipc.asm）
>
> 被测对象：09-auipc 的微码里那个 `abus_sel_past_pc`。
>
> 期望 rd = **本条 auipc 的地址** + (uimm20 << 12)
> 常见错误写成 bus 4 (`abus_sel_pc` = pc_pointing = 下一条取指地址)，
> 那样每条都偏 4 字节。2F-jal 里两者的分工是这个区分的最好判据：
> 返回地址用 abus_sel_pc，PC 相对目标用 abus_sel_past_pc
>
> 为什么读内存而不是直接读寄存器堆：
> 走 `sw` 落地，等于把"ALU 算出 -> 写回 rd -> 存进内存"整条路都验了。
> 直接掏 soc.cu.rf.u_ram.mem[5] 只能证明寄存器写对了，证明不了写口选择对。
>
> 判据（与 auipc.asm 的注释一一对应）：
> check1 addr-of-auipc   mem[0x100] == 0x00000040  （用错 bus 4 会得 0x44）
> check2 neighbour       mem[0x104] == 0x00000044  （相邻两条恰好差 4）
> check3 negative-imm    mem[0x108] == 0xFFFFF048  （0x48 - 4096，零扩展回绕）
> check4 pcrel-forward   mem[0x10C] == 0x00000800  （auipc+addi 一对取 @target）
> check5 pcrel-backward  mem[0x110] == 0x00000058  （同一对往回取 @symref，负位移）
>
> 说明：check 的 note 一律 ASCII —— `$display("%0s", <宽 reg>)` 打印多字节
> UTF-8 汉字会被截断成乱码，本仓库其它 tb 也踩过，这里不跟。
>
> 输出：
> 每条: "  PASS/FAIL  <name>  <说明>"
> 汇总: "AUIPC SUMMARY: <pass>/3 PASS, <fail> FAIL"
> 结论: "AUIPC RESULT: PASS" / "AUIPC RESULT: FAIL (...)"
> run_auipc.sh 以退出码 0/1 反映结论。

## `test-instr/autotest/blink2_tb.v`

### 原第 1–30 行

> blink2_tb.v -- 端到端：两个线程、两颗 LED、**各自不同的间隔**
>
> bash test-instr/autotest/run_blink2.sh       <- 用这个，别单独跑 vvp
>
> 它验的是整套东西：C 工具链 -> 两个目标文件链接 -> 微码 CPU -> 北桥 -> gpio_reg
> -> ODR[1:0]，并且**真的在运行时发生了上下文切换**。
>
> 判据（全看 ODR 引脚上的"物证"，不信程序自报）
> 1. 两颗 LED **都在翻**（不是某一颗卡住 / 整个程序跑飞）。
> 2. 各自**周期恒定**（抖动 < 半个时间片）。
> ⚠ 这一条是最强的判据：`delay_ticks()` 把"起点"放在一个寄存器里，
> 如果上下文切换漏存/错存了任何一个寄存器，起点就会被改写，
> 周期立刻乱掉。周期稳 = 15 个寄存器一个没丢。
> 3. 两个周期之比 ≈ DELAY0_TICKS : DELAY1_TICKS（= 2:1）。
> 这一条证明两件事：**切换真的在发生**（否则只有先跑的那个能翻），
> 以及时间片确实是各自独立的（不是谁先谁后靠运气）。
> 4. ODR[7:4] 全程恒 0（那是 LCD_DEN + I2S 三根线，翻 LED 不该碰它们）。
> 5. **没有任何一拍两位同时变化**（那就意味着一次"丢失更新"的读改写）。
> 6. 全程 0 次总线违规。
>
> 仿真参数（时间被压缩，见 run_blink2.sh 的 -D）：
> TICK_CYCLES=200  DELAY0_TICKS=4  DELAY1_TICKS=2
> -> LED0 周期 800 拍，LED1 周期 400 拍
>
> 输出：每条 "  PASS/FAIL  <name>  <说明>"
> 汇总 "BLINK2 SUMMARY: <pass>/<total> PASS, <fail> FAIL"
> 结论 "BLINK2 RESULT: PASS" / "BLINK2 RESULT: FAIL (...)"

### 原第 38–42 行

> ⚠ 周期**绝对值**不是这份 tb 该管的事：它由 delay_loops 的 CPI 决定，
> 换个编译器/优化就变。这里只钉三件**与实现无关**的事：
> 1) 两颗灯都在翻（说明两个线程都在被调度）
> 2) 各自的周期**恒定**（说明 15 个寄存器一个没丢）
> 3) 周期之比 ≈ LED1_LOOPS : LED0_LOOPS

### 原第 176–183 行

> 3) 周期各自对上期望值，且比值是 2:1
> 比"绝对拍数"更重要：它证明**切换在发生**（只有一个线程能跑的话，
> 另一颗灯永远不动，前面的检查就挂了）并且时间片是独立的。
> 3b) 周期之比 ≈ DELAY1_LOOPS : DELAY0_LOOPS
> 这条比"绝对拍数"重要得多：它证明切换真的在发生（否则只有先跑的
> 那个能翻），而且两个时间片是各自独立的。
> 比的是**均值**，单看某一对会被"时间片量化"（延时只有一两个时间片时
> 抖动就是一整个时间片）带偏。

## `test-instr/autotest/board_isa_test.c`

### 原第 1–29 行

> board_isa_test.c -- 在**真板**上验证新 ISA 的硬件指令
>
> 覆盖：srai / sra / lb / lbu / lh / lhu / sh / (sb、sw、lw 顺带) / sextb / sexth
> + stdlib/stdint.h 的定宽整型（int8_t/uint8_t/int16_t/uint16_t/...）
>
> 为什么单独有这个文件
> c_ops_probe.c + c_ops_tb.v 是在**仿真**里比内存（tb 逐字核对）；这个文件
> 是在**综合后的比特流**上跑，结果从**用户串口**打出来，一眼能看谁错：
>
> python3 tops/dbg/dbg_host.py --port /dev/ttyUSB2 \
> --prog test-instr/autotest/board_isa_test.c --no-run
> # 然后看用户串口（板上 CH340 = /dev/ttyUSB0 @115200）
>
> 比特流必须是带 `-D USE_USART` 的（make full / 或 user_flags 里带上），
> 否则 uart_dev 不在设计里，uart_putc 的 `while (!tx_ready)` 会死等
> （见 devices/std-uart/uart.h 头注释）。
>
> 写法要点：
> · 被测量的变量全部 volatile，防止 cproc/qbe 在编译期把常量折掉，
> 那样真正被测的 ALU/访存指令根本没发出来；
> · 类型全部用 stdlib/stdint.h 的定宽名字（int8_t 等），顺带验证这套
> 8/16 位类型在 cproc/qbe 上的宽度和行为——本项目以前只定义过 uint32_t。
>
> ⚠ andi / ori / xori 三项要 **2026-10-18 之后重新综合**的比特流才有
> （它们的微码 0A/0B/0C 是那天加的，旧比特流的 BSRAM 里没有）。
> 旧比特流上跑会在这三项 FAIL，其余项不受影响。

## `test-instr/autotest/br.asm`

### 原第 1–40 行

> br.asm -- 6 条条件分支单独测试（beq / bneq / bgt / blt / bge / ble）
>
> 每条分支测**两个方向**，共 12 个检查点，正好占满 r3..r14：
> * ".T" = 条件成立，**应该跳转**到目标标签；
> * ".N" = 条件不成立，**应该不跳**、顺序执行下一条。
>
> 观测手段：每条只占 1 个寄存器，用"哨兵值"区分三种结局 ——
> 期望值       -> 正确
> 0x00000BAD   -> 走错分支（该跳没跳 / 不该跳却跳了）
> 0x00000000   -> 整段被跳过（PC 算错，既不进正确路径也不进错误路径）
> 探针式布局（以"应跳"为例）：
> beq   r1, r2, @T
> addi  rN, r0, 0x0BAD     <- 没跳：错误证据
> jal   r0, r0, @T_e       <- 挡住"错误证据顺延进正确路径"
> @T:  addi  rN, r0, <期望>
> @T_e:
> "不应跳"把两段对调即可。
>
> 注意：这里用了 `jal r0, r0, @label` 做无条件跳过 —— jal 已经在
> run_jmp.sh 里单独验证过（9/9）。被测的 6 条分支**不用**来做自己的流程控制，
> 保证不会循环论证。
>
> 操作数（避开符号问题，都用正数）：
> beq  : 5 == 5 应跳 / 5 == 6 不应跳
> bneq : 5 != 6 应跳 / 5 == 5 不应跳
> bgt  : 9 >  5 应跳 / 5 >  9 不应跳
> blt  : 5 <  9 应跳 / 9 <  5 不应跳
> bge  : 9 >= 5 应跳 / 5 >= 9 不应跳
> ble  : 5 <= 9 应跳 / 9 <= 5 不应跳
>
> 期望值表（必须与 br_tb.v 的 expected[] 一致）：
> r3  beq.T  = 0x0A1     r4  beq.N  = 0x0A2
> r5  bneq.T = 0x0B1     r6  bneq.N = 0x0B2
> r7  bgt.T  = 0x0C1     r8  bgt.N  = 0x0C2
> r9  blt.T  = 0x0D1     r10 blt.N  = 0x0D2
> r11 bge.T  = 0x0E1     r12 bge.N  = 0x0E2
> r13 ble.T  = 0x0F1     r14 ble.N  = 0x0F2
> r15 marker = 0x0AA

## `test-instr/autotest/br_tb.v`

### 原第 1–24 行

> br_tb.v -- 6 条条件分支单独测试台（配合 br.asm）
>
> 用法：用同目录 run_br.sh（汇编 + 编译 + 从仓库根运行），别单独跑 vvp。
>
> 工作方式：
> 1. 上电前把 br.asm 的 hex 预装进 SoC 的 virt_sram（先整块清零）。
> 2. 释放复位，等 r15 == 0xAA（br.asm 末尾写的 marker）。
> 3. **无论是否等到 marker 都全量采样**：分支一坏流程就乱跑，
> 超时本身就是证据，直接读寄存器堆 r3..r14（顺序对应 12 个检查点）。
>
> 三种结局可直接判读：
> 期望值      -> 正确
> 0x00000BAD  -> 走错分支（该跳没跳 / 不该跳却跳了）
> 0x00000000  -> 整段被跳过（目标 PC 算错）
>
> 波形：+vcd= 指定路径（run_br.sh 传 build/br.vcd），只导关键信号。
>
> 输出：
> 每条:  "  PASS  <name> r<N> got=0x... [exp=0x...]"
> 汇总:  "BR SUMMARY: <pass>/12 PASS, <fail> FAIL"
> 结论:  "BR RESULT: PASS" 或 "BR RESULT: FAIL (...)"
> run_br.sh 以退出码 0/1 反映结论。

## `test-instr/autotest/breath_tb.v`

### 原第 1–25 行

> breath_tb.v -- 端到端：C 程序生成波形数组，DMA 把它搬到 GPIO 做呼吸灯
>
> bash test-instr/autotest/run_breath.sh
>
> 判据不看程序自报，全部从**总线上的客观事实**和**引脚波形**量出来：
> 1. LED0（gpio 引脚）的占空比必须"一路升到顶再一路降回来" —— 这就是呼吸；
> 2. 占空比窗口直接对着 data1 里的波形数组数 1 的个数，两边必须一致
> （证明"生成的数组"和"看到的亮度"是同一个东西）；
> 3. DMA 主机口上的每一笔写事务都必须打在 GPIO、byte_en=1、数据只有 0/1；
> 每一笔读事务都必须落在 data1 的 256 字节窗口里；
> 4. **全程零违规**：CPU 与 DMA 的每一次所有权交接都不能撞车
> （PERR 一旦置起就说明交接时序错了）；
> 5. 有卡死兜底：一个窗口迟迟出不来就报 FAIL 并打印总线计数，而不是挂住。
>
> 亮度窗口怎么切
> 每一级亮度的流程是"停 DMA（busy=0）-> 重填数组 -> 再启动（busy=1）"，
> 所以 `soc.dma.busy` 的每个**上升沿**就是一级亮度的起点。窗口 = 两个上升沿
> 之间，里面正好是一整段连续 PWM（HOLD 个周期）。用它的 on/总拍数当占空比。
>
> 用 -DHOLD=n 编出短版程序时（run_breath.sh 的 SIM_HOLD），窗口划分完全一样，
> 只是"每级亮度的槽数"变少 —— 判据里的绝对拍数会跟着变，所以这里全部按
> **相对量**（占空比、每窗口写事务数比例）来判，不写死拍数。

### 原第 268–271 行

> 期望占空比 = (数组里 1 的个数 / 256) × (DMA 真正在跑的时间 / 一级的总时间)
> 后者把这个窗口里"停机重填"那段空隙算进去 —— 它随 HOLD 变化，
> 所以这么写的好处是：**同一套判据在 HOLD=4 和 HOLD=125 下都成立**。

## `test-instr/autotest/c_ops_probe.c`

### 原第 1–54 行

> c_ops_probe.c -- 后端新增操作的**语义自检**（不是"能编过"就算）
>
> 被测的东西（2026-10：ISA 补齐了硬件加载/符号扩展/算术右移）：
> 1. `unsigned short` 读：QBE 的 loaduh -> `lhu`
> 2. `short` 读（有符号）：QBE 的 loadsh -> `lh`
> 3. 16 位写：QBE 的 storeh -> `sh`
> 4. `signed char` 读 / 8→32 扩展：loadsb -> `lb`；extsb -> `sextb`
> 5. 16→32 符号扩展：extsh -> `sexth`
> 6. 有符号整数 `>>`：常数 -> `srai`，变量移位量 -> `sra`
> 7. plain char 零扩展：loadub -> `lbu`
>
> 为什么必须有这个测试
> 这些地方都是"**能编过**但**可能算错**"的典型：16 位访问如果符号扩展没处理
> 对，0x80xx 会变成 0xFFFF80xx；算术右移如果忘了填符号位，-32>>3 会得到
> 0x1FFFFFFC。编译通过、汇编通过、链接通过，只有跑起来才看得出来。
>
> 判据：程序把结果写成 8 个字放在 block0 的 0x1000，tb 逐字核对；
> 写 0x0FFC = 0xC0DE 表示跑完。
>
> +0x00  loaduh  期望 0x00001234
> +0x04  storeh  期望 0x0000ABCD（写进去再读回来）
> +0x08  sar -32>>3   期望 0xFFFFFFFC
> +0x0C  sar -32>>1   期望 0xFFFFFFF0
> +0x10  sar -32>>31  期望 0xFFFFFFFF
> +0x14  sar -32>>0   期望 0xFFFFFFE0（n=0 的边界）
> +0x18  100>>3       期望 0x0000000C
> +0x1C  (-32>>4) 存进 16 位再读回  期望 0x0000FFFE
> +0x20  loadsh 全局 -2            期望 0xFFFFFFFE
> +0x24  loadsh 全局 -32768        期望 0xFFFF8000（符号扩展边界）
> +0x28  loadsh 全局  32767        期望 0x00007FFF（正数不能补 1）
> +0x2C  storeh 负数后 loadsh      期望 0xFFFFFFE0
> +0x30  loadsh 栈槽局部 -3        期望 0xFFFFFFFD
> +0x34  loadsh 寄存器地址（指针）  期望 0xFFFFFFE0
> +0x38  extsh：int 0x8000 -> short -> int  期望 0xFFFF8000
> +0x3C  负 short 参与算术（>>1）   期望 0xFFFFFFF0
> +0x40  storeh 全局后 data 仍被使用 期望 0xFFFFFFF9（-7）
> +0x44  loadsb 全局 -1            期望 0xFFFFFFFF（lb 零扩展，后端补符号）
> +0x48  loadsb 全局 -128          期望 0xFFFFFF80
> +0x4C  loadsb 寄存器地址（指针）  期望 0xFFFFFF80
> +0x50  storeb 负数后 loadsb      期望 0xFFFFFFFE（-2）
> +0x54  extsb(0x80)               期望 0xFFFFFF80
> +0x58  plain char 0xA5（无符号） 期望 0x000000A5
> +0x5C  变量移位量 sar（-32 >> sh，sh=3） 期望 0xFFFFFFFC（R 型 sra）
>
> 注意
> * `neg` 必须是 volatile：否则 cproc/QBE 会在编译期把 `neg >> 3` 折成常量，
> 测的就不是后端合成了。
> * 全程不用乘除法（默认构建把乘除单元裁掉了）；0x1000+4*i 的地址由
> 常量表达式在编译期算好，不生成乘法。
> * 用 `void main`：crt0 是 `jal zero, zero, @main`，不接返回值。

## `test-instr/autotest/c_ops_tb.v`

### 原第 1–17 行

> c_ops_tb.v -- 新 ISA 指令（lbu/lb/lhu/lh/sh/srai/sra/sextb/sexth）的整机语义测试
>
> bash test-instr/autotest/run_c_ops.sh
>
> 它验的是"**算得对**"，不是"编得过"：
> 程序（c_ops_probe.c，经 cproc → qbe → 汇编器）把 27 个结果字写在 block0
> 的 0x1000，末尾往 0x0FFC 写 0xC0DE；本 tb 等 done magic，然后逐字核对。
>
> 判据表与 c_ops_probe.c 头部一一对应。
>
> 为什么要跑整个 SoC 而不是只看汇编：
> 16 位读写/符号扩展/算术右移的错法都是"静默算错"（符号扩展、符号位填充），
> 汇编看起来完全正常。只有真跑一遍才能抓住。
>
> 完成标志：C 设不了 r15，所以用 0x0FFC 的 done magic（沿用 dma_e2e 的约定）。

## `test-instr/autotest/csr_tb.v`

### 原第 1–20 行

> csr_tb.v -- CSR 指令（csrr / csrrw）功能回归
>
> 判据三条，都不看总线、不看控制字：
>
> 1. 直接读寄存器堆本体 `soc.cu.rf.u_ram.mem[组号*16 + 寄存器号]`。
> CTX 是 BSRAM 地址的高位，所以这些值能同时成立，才说明 CSR 真的接到了
> 地址高位上 —— 任何"写了个寂寞"的实现都会在这里露馅。
>
> 2. 记录 `soc.cu.ctx_r` 每一次实际变化，和期望的跳转序列比对：
> 0 -> 1 -> 3 -> 0
> `csrr` 不该改 ctx，所以那几条不出现。
>
> 3. 未实现的 CSR 号必须读 0（不能是 x）—— 由 r13 那一项钉住。
>
> 采样点用 negedge：ctx_r 在 posedge 更新，negedge 采到的已经是新值，
> 不跟 DUT 的 always 块抢同一个沿。
>
> 运行：bash test-instr/autotest/run_csr.sh

## `test-instr/autotest/dma_e2e.asm`

### 原第 1–46 行

> dma_e2e.asm -- 端到端：CPU **真的去使用** DMA（不是组件级单测）
>
> 与 dma_tb.v 的分工
> dma_tb.v  : 只例化 dma_ctrl，tb 自带一个小译码器当北桥 —— 验"引擎搬得对不对"
> 本程序    : 走**整个 SoC**（CPU → 北桥 → dma_ctrl → 北桥 → 设备），
> 验"程序能不能把 DMA 用起来、用对、用坏时会不会卡死"
>
> 它做的事（四段）
> 1. CPU 把源数据填进 data1、把目标 data4 清零（此刻两块都还归 CPU）
> 2. **故意违规**：不给所有权就启动 —— 期望 DMA 第一笔读就被拒、
> STAT.err=1、data4 一个字节都没被写、PERR 记下"设备 1 / 违规方是 DMA"
> 3. **正常搬运**：OWN 把 data1 与 data4 交给 DMA，启动，轮询 busy，
> 顺便数轮询圈数（判据 B：等待期间 CPU 确实在跑，没有停摆）
> 4. **收回所有权**再把 data4 读回来逐字比对（这正是 §2.3 的
> "填 → 交 → 启动 → 完成 → 收回"）
>
> 为什么源和目标都必须先交给 DMA
> DMA 搬运时**两侧都是它自己在访存**，所以 data1（源）和 data4（目标）都得
> 是 own=1。代价是搬完之后 CPU 读不了 data4 —— 必须先写 OWN 收回来。
> 这不是缺陷，就是排他所有权的语义（§2.2）。
>
> 结果字（全部写在 block0 的 0x1000 起，共 8 个字）
> +0x00 [0] 违规后的 STAT      期望 err=1(bit2)、done=0(bit1)、busy=0(bit0)
> +0x04 [1] PERR               期望 valid=1(bit15)、dev=1、is_dma=1(bit4)、is_cpu=0
> +0x08 [2] 违规后的 data4[0]  期望 0（一个字都没写进去）
> +0x0C [3] 正常搬运后的 STAT  期望 done=1(bit1)、busy=0、err=0
> +0x10 [4] 等待期间的轮询圈数 期望 > 3（判据 B）
> +0x14 [5] 比对失败字数       期望 0
> +0x18 [6] data4[0]           期望 0xA5A50000
> +0x1C [7] data4[63]          期望 0xA5A5003F
>
> 寄存器分工
> r4  = DMA 寄存器基址 0xFFFF_FC00     r9  = bus_ctrl_reg 基址 0xFFFF_FC20
> r10 = 结果字写入指针                 r11 = 轮询圈数
> r12 = 比对失败字数                   r15 = 结束 marker 0xAA
>
> 汇编/运行
> bash test-instr/autotest/run_dma_e2e.sh

## `test-instr/autotest/dma_e2e.c`

### 原第 1–39 行

> dma_e2e.c -- 端到端（C 版）：CPU 程序真的去使用 DMA
>
> 与 dma_e2e.asm 是同一件事的两份实现，**结果字布局完全一致**，所以共用
> 同一个 tb（dma_e2e_tb.v）。这样跑一遍就同时验了两件事：
> 1. DMA 能被程序用起来；
> 2. C 工具链（cproc → qbe → 汇编器）在新内存图下仍然能用。
>
> 编译链条（见 run_dma_c.sh）：
> cproc -emit-qbe  →  qbe  →  汇编器  →  字级 hex  →  iverilog/vvp
>
> 几点值得记下的（都是这次踩出来的）
> * **栈顶**：crt0 的 `lui sp, <x>` 由 qbe 的 myrisc32 后端
> （tools/cproc-qbe-cc/qbe-1.2/myrisc32/emit.c）硬编码。新内存图下 RAM 只有
> 低 32K，所以那里必须是 `lui sp, 0x4`（sp = 0x4000 = block0 顶端）。
> 源码改了**必须重编 qbe**，否则栈落在 0x10000 的空洞里 —— 现象是"能跑但
> 一用栈就错"，极难查。
> * **不要用数组下标**：`a[i]` 对 `int*` 要乘 4，而乘除单元在 alu.v:62 被
> `ifdef USE_MULDIV` 整块裁掉（默认关闭）。本文件全部用指针自增，生成的
> 代码里不需要乘法。
> * **32 位常量**：`li` 只有 16 位立即数，所以 `0xA5A50000` 这种要走
> lui+addi —— 后端 loadcon 会自己拆，但 `0xFFFF_FC00` 直接写成负数常量
> （`-0x400`）最省事。
>
> 结果字（写在 block0 的 0x1000 起，8 个，与 .asm 版逐项对应）
> +0x00 违规后的 STAT      期望 err=1、done=0、busy=0
> +0x04 PERR               期望 valid=1、dev=1、is_dma=1、is_cpu=0
> +0x08 违规后的 data4[0]  期望 0
> +0x0C 正常搬运后的 STAT  期望 done=1、busy=0、err=0
> +0x10 等待期间的轮询圈数 期望 > 3（判据 B）
> +0x14 比对失败字数       期望 0
> +0x18 data4[0]           期望 0xA5A50000
> +0x1C data4[63]          期望 0xA5A5003F
>
> 完成标志：C 里改不了 r15，所以往 0x0FFC 写一个 done magic（0xC0DE）；
> tb 接受"r15=0xAA"或"done magic"任意一种。

## `test-instr/autotest/dma_e2e_tb.v`

### 原第 1–20 行

> dma_e2e_tb.v -- 端到端：跑整个 SoC，让 **CPU 程序真的去用 DMA**
>
> bash test-instr/autotest/run_dma_e2e.sh
>
> 与另外两个 DMA 测试的分工
> run_dma.sh     只例化 dma_ctrl + 自带小译码器  → 验"引擎搬得对不对"
> run_owner.sh   只例化北桥 + bus_ctrl_reg       → 验"谁能让谁碰"
> 本套           跑**整个 SoC + 微码 + 汇编**     → 验"程序能不能把 DMA 用起来"
>
> 它怎么判
> 1. 程序自己把 8 个结果字写在 block0 的 0x1000，tb 逐个核对；
> 2. **另外**从 DMA 的主机口独立数一遍"写事务"（`soc.dma.m_req_*`）——
> 这是不信程序的物证：违规那次必须 0 笔写，正常那次必须恰好 NCPY 笔；
> 3. 再直接从 RAM 里逐字比对 data1 与 data4（不依赖程序自报）。
>
> 期望值全部与 dma_e2e.asm 头部的表一一对应。

### 原第 64–68 行

> 独立计数：DMA 主机口上的**写事务**（不信程序自报）
> 违规那次应该 0 笔（第一笔是读 data1 就被拒了，一次都没写成）
> 正常那次应该恰好 NCPY 笔

### 原第 78–82 行

> 违规监视：只打**上升沿**（一笔违规会持续好几拍，全打会把日志淹掉）。
> 这是很好的"物证"：它的每一项都能直接指出是谁、在什么地址上撞了谁。
>
> 顺带在**第一次 DMA 违规的那一刻**给写事务计数做个快照 —— 后面正常搬运
> 会让 nwr 涨到 64，所以不能拿最终值去判"违规时一笔都没写成"。

## `test-instr/autotest/dma_tb.v`

### 原第 1–45 行

> dma_tb.v -- 【组件测试】DMA 控制器 dma_ctrl 的单元测试
>
> 只例化 dma_ctrl + 一块真内存（wide_ram + ram_win_adapter）+ 一个虚拟 GPIO
> （真 gpio_reg 一段 1 位引脚 + tb 侧 32 位记录器），**不跑 CPU / 微码 / 汇编**，
> 直接打 dma_ctrl 的 req_* 寄存器口来配置和启动。
>
> 为什么单独测：DMA 的职责是"读一个地址、写一个地址、按步长走、数够次数就停"，
> 和北桥的仲裁/所有权、CPU 微码一点关系都没有。直接驱动它的寄存器口，
> 可以把「启动/完成/中止/违规/循环」「宽度」「步长（含倒序、跨步采样）」
> 「W1C」一条条钉死，不受取指时序干扰，也不用等 P0/P1 的内存图改造。
>
> ── 被测语义（对应 doc/dma-design.md §4.1 / §5.3）────────────────────────
> 一次传输 = 一笔读事务 + 一笔写事务，顺序执行。
> 七个寄存器：SRC / DST / LEN / CTL / STAT / SRC_INC / DST_INC。
> LEN 是**次数**不是字节数；写 CTL[0]=1 启动、=0 中止；
> done/err 是 sticky + W1C。
>
> ── 步长是 32 位补码（这是本 tb 后半段的重点）────────────────────────────
> addr <= addr + INC，最高位为 1 就是往低地址走，不需要方向位。
> 0x0000_0000 固定        -> 打固定外设（TC5 的 GPIO 波形）
> 0x0000_0004 每次 +4     -> 顺序搬字
> 0xFFFF_FFFC 每次 -4     -> 倒序搬字（TC14）
> 0x0000_0003 每次 +3     -> 每 3 字节采样一次（TC15）
> 步长与宽度**互相独立**，所以 width=1 + SRC_INC=3 + DST_INC=1 就是
> "每 3 字节取 1 字节，写成连续字节流"。
>
> ── 本 tb 的主场景：内存 → 虚拟 GPIO 的波形输出 ──────────────────────────
> TC5：114 个 4 字节样本从内存搬到固定地址的 GPIO（src 自增、dst 固定），
> 逐笔比对写出去的数据序列 —— 这就是 doc/dma-design.md §0 的判据 A。
> 判据 B（CPU 零停摆）这里测不了：组件级没有 CPU，那是 P3 的事。
>
> ── 用法 ──────────────────────────────────────────────────────────────────
> bash test-instr/autotest/run_dma.sh
> 或手动（不依赖微码/汇编，任何目录都能跑）：
> iverilog -g2012 -D sim -I rtl-design -s dma_tb -o /tmp/dma_tb.vvp \
> rtl-design/dma_ctrl.v rtl-design/wide_ram.v rtl-design/ram_win_adapter.v \
> rtl-design/gpio_reg.v test-instr/autotest/dma_tb.v
> vvp /tmp/dma_tb.vvp
>
> 输出：
> 每条: "  PASS/FAIL  <name>  <说明>"
> 汇总: "DMA SUMMARY: <pass> PASS, <fail> FAIL"
> 结论: "DMA RESULT: PASS" / "DMA RESULT: FAIL (...)"

### 原第 50–53 行

> 地址常量（新内存图：RAM0 = 0x0000-0x0FFF，MMIO 槽1 = 0x1000-0x1FFF）
> 本 tb 不依赖内存图改造，只是借用了这套约定，免得以后改两遍。

### 原第 125–132 行

> tb 侧的小译码器：把 DMA 的主机口接到两个从机
> RAM  : 0x0000-0x0FFF  -> wide_ram + ram_win_adapter（窗口语义，和 soc 里一样）
> GPIO : 0x1000-0x1FFF  -> gpio_reg（真设备，8 位准双向）
> ⚠ 它是**准双向口**：写 1 = 输出级释放，靠弱上拉给高。tb 里没有
> 上拉（.cst 对 iverilog 不可见），所以必须显式加 pullup，
> 否则写 1 的位读到 z —— 那是 tb 缺模型，不是 RTL 的错。

### 原第 170–173 行

> 按**字节地址**读内存里的一个字节/半字/字
> ⚠ 不能写 mem[W(0x500+i)][7:0]：0x501 和 0x500 是同一个字，
> 要按 a[1:0] 选字节。宽 RAM 是字数组，适配器给它套的是"窗口语义"，
> 校验时必须跟着按字节地址取，否则测的是自己的笔误不是 RTL。

## `test-instr/autotest/dma_vs_cpu.asm`

### 原第 1–21 行

> dma_vs_cpu.asm -- CPU 版「RAM -> GPIO」拷贝循环（性能基线）
>
> 用途：量出"用 CPU 搬数据到 GPIO"的拍数/样本，作为 DMA 的对照组。
> 配套：test-instr/autotest/dma_vs_cpu_tb.v + run_dma_vs_cpu.sh
>
> ⚠ 这支程序要能被仿真和真板**共用**（doc/dma-design.md P5 的上机测量
> 要用同一份），所以只依赖两件事：RAM 里 0x1000 处的源数据、GPIO 地址。
> 内存图按 §3 调整后的现状：
> * 源数据 0x1000 → 新图下 block0 是 16K，地址仍然有效
> * GPIO → 0xFFFF_F800，从 r0 出发写 -0x800(r0) 即可，不需要基址寄存器
>
> 循环体 5 条指令，逐条实测代价（含取指）：
> lw   14 拍      sw   12 拍     addi  9 拍     bneq  10 拍
> 合计 54 拍/样本；其中取指 8 拍/条，占 40/54 = 74%。
> 这就是"CPU 搬数据慢"的全部原因 —— 不是搬得慢，是取指贵。
>
> 汇编：
> tools/assembler/bin/myrisc32-none-abi-as \
> -i test-instr/autotest/dma_vs_cpu.asm -o /tmp/dma_vs_cpu.hex -f hex

## `test-instr/autotest/dma_vs_cpu_tb.v`

### 原第 1–29 行

> dma_vs_cpu_tb.v -- 【性能对照】CPU 搬数据到 GPIO 的拍数基线
>
> 跑 dma_vs_cpu.asm（5 条指令的拷贝循环），量出**拍/样本**，
> 和 DMA 版实测值（6.00 拍/样本，来自 dma_tb.v 的 114 次波形输出）对比。
>
> 为什么要有这个测试
> doc/dma-design.md §9.5：DMA 的价值不能只写"更快"，得有个可复现的数。
> 这支 tb 就是那个数在**仿真侧**的锚点：
> * 功能上：100 个样本必须一个不少、一个不错地写到 GPIO；
> * 性能上：拍/样本要落在护栏区间里 —— 一旦有人把取指/RAM 通路弄慢了
> （比如又把宽 RAM 换回字节串行），这里会立刻红。
>
> ⚠ 拍数是**仿真值**，是零延迟模型。真板上会受 BSRAM 读延迟、桥的 mux
> 层数、GPIO 扇出影响，所以 doc 的 P5 要求上机再量一次。这份 tb 和
> 那支 .asm 就是上机要复用的同一份程序。
>
> ⚠ 现在 DMA 还没接进 soc（P0/P1 未做），所以这里只量 CPU 侧，DMA 侧
> 引用的是 dma_tb 实测的常数。等 P1/P2 做完，把 DMA 也接上以后，
> 这个 tb 可以顺手扩成"真的在同一次仿真里两边都跑一遍"。
>
> ── 用法 ──────────────────────────────────────────────────────────────────
> bash test-instr/autotest/run_dma_vs_cpu.sh
>
> 输出：
> 汇总: "DMA_VS_CPU SUMMARY: <pass> PASS, <fail> FAIL"
> 结论: "DMA_VS_CPU RESULT: PASS" / "DMA_VS_CPU RESULT: FAIL (...)"

### 原第 59–65 行

> 观测：GPIO 写事务 + 它写出去的数据
> 北桥改成 2 主 10 从之后，"公共通路 s_we/s_wdata"没有了，每个设备有自己
> 一套端口。GPIO 是设备号 7，所以看 d7_* 即可。
> d7_valid = req_valid && gpio 被选中，而 gpio_reg 的 ready/done 恒 1，
> 所以 CPU 的写事务只持续一拍，(d7_valid && d7_we) 恰好一拍。

## `test-instr/autotest/intr_cpu.asm`

### 原第 1–69 行

> intr_cpu.asm -- 【CPU 带中断测试的程序】中断进入 + 中断返回(iret)（配合 intr_cpu_tb.v）
>
> 被测对象：
> * 中断进入：mcode_ctrl_v2.v 里硬布线的 `interrupt_pending -> 32'h00002003`
> （微码源 00-0-interrupted-ifetch，注意它被 mcode_packer.py 排除、
> 不参与打包，真正生效的是 RTL 里那句硬编码）；
> * 中断返回：50-iret 微码 + cpu_2bus_ver.v 的 iret_addr / isr_running。
>
> 和别的测试套不同，这里 tb 必须**主动制造中断**：exti[] 经 irq_map.v 直连
> 中断线（2026-11 起一位一个源，不再与定时器/UART 线或）：
> exti[0] = INT0 = **irq2**，exti[1] = INT1 = **irq3**。
>
> 握手（tb 与程序之间用内存里的字通信，避免 tb 去猜 PC 数值）：
> mem[0x3F0] = 1 -> tb 拉高 exti[0]，制造第一次中断（irq2 -> ISR0 @0x280）
> mem[0x3F4] = 1 -> tb 拉高 exti[1]，制造第二次中断（irq3 -> ISR1 @0x2B0）
>
> 观测手段 —— 运行日志（log）：
> 主程序先把 9 个编号预置到 r1..r7/r12/r13，然后做 9 组
> sw   rN, 0(r10)        <- 把第 N 个编号追加进日志
> addi r10, r10, 4       <- 日志指针 +4
> 中断会插在这 9 组里的任意一条指令之前（那条指令还没执行）。正确行为：
> 日志恰好是 1,2,...,9，每个一次。
> 每一个"组内指令"被跳过/重跑都会破坏这个序列：
> 跳过 sw    -> 该编号永久缺失（该格保持 0）；
> 跳过 addi  -> 下一组覆盖上一格，同样缺一个编号；
> 重跑 addi  -> 指针多走一格，出现空洞；
> 重跑 sw    -> 同一编号出现两次。
> 所以这条判据能精确定位 iret 的 ±4 返回地址错误。
>
> ⚠ ISR0 **不许碰 r10**（2026-10-05 修）：
> 原先 ISR0 是"继续用 r10"往日志里插 0xAA 的。那是个竞争：
> 主程序一组是 `sw` / `addi` 两条，而中断只在指令边界被接受 —— 它完全
> 可能落在这一组的**两条之间**。此时 r10 还是主程序刚写过的那个格子，
> ISR0 的 `sw r8, 0(r10)` 就把它覆盖掉、再由 ISR0 的 `addi` 推进指针，
> 于是主程序那条编号永久丢失、且日志里多出一个空洞。
> （实测就是这样：主程序 `sw r1` 在 0x58 已把 1 写进 0x300，中断在随后的
> 边界被接受、iret_addr=0x5C 完全正确，但 ISR0 把 0x300 改成了 0xAA。）
> 现在 ISR0 的 marker 写独立地址 0x3FC，日志只由主程序写，就不再有竞争。
> 要验的"±4 返回地址错误"照样抓得住（见上面那张表）。
>
> 寄存器分工：
> r1..r7,r12,r13 = 预置的编号 1..9（ISR 不碰这些）
> r9  = 0xFFFF_F000  intr_ctrl 基址（代码里是 li r9, -0x1000）
> r10 = 0x0000_0300  日志写入指针（**只有主程序用**）
> r11 = ISR 用的 intr_ctrl 基址临时
> r14 = 0xBB          ISR1 的证据（主程序在 wait2 里等它）
> r15 = 0xAA          marker
>
> 数据地址：
> 0x300..0x33F  运行日志（**只有** 9 个编号 + 结束符 0x7FF）
> 0x3DC         "iret 被重定向"证据（landing 写 0xCC；没重定向则保持 0）
> 0x3E0         iret_addr（intr_ctrl 的 MMIO：读=被中断的 PC，写=换返回地址）
> 0x3E4         ISR0 通过 MMIO 读到的 iret_addr（tb 拿它和 pc_at_intr 对拍）
> 0x3F0 / 0x3F4 握手字（tb 拉中断用）
> 0x3F8         ISR1 的独立证据字
> 0x3FC         ISR0 的独立证据字（不占日志）
>
> 期望值（必须与 intr_cpu_tb.v 一致）：
> check1 intr-taken   mem[0x3FC] == 0xAA（ISR0 进入过）
> check2 intr-entry   pc 到达过 0x280（配置的 isr_entry）
> check3 ret-seqn     日志有结束符 0x7FF，且恰为 1..9
> check4 ret-once     1..9 里没有编号重复
> check5 ret-wr-cnt   数据区(低位 RAM)写事务 = 16
> check6 ret-marker   r15 == 0xAA
> check7 intr2-taken  mem[0x3F8] == 0xBB（iret 之后还能再次进入中断）
> check8 iret-read    mem[0x3E4] == 中断被接受那一拍的 PC（软件能读回被中断的 PC）
> check9 iret-redir   mem[0x3DC] == 0xCC（软件写 0x3E0 之后 iret 真的落到那儿）

### 原第 138–145 行

> landing @0x200：**只有"iret 被重定向"才会执行到这里**
> ISR1 把 iret_addr 改成 0x200 再 iret，于是控制流不回到被中断处、而是落到这。
> 这里写 0xCC 到 0x3DC 作为证据，然后汇入 fin:。
> 如果重定向**没生效**，iret 会正常返回到 wait2 里 —— 那条路也会走到 fin:
> （因为 ISR1 已把 r14 置成 0xBB），但 0x3DC 保持 0，check8 就会 FAIL。
> 放在 0x200 是因为主程序只到 ~0x0C0、ISR0 在 0x280，中间这段本来就空着。

### 原第 152–160 行

> ISR0 @0x280：把 0xAA 写到**独立地址 0x3FC**（不占日志，见文件头的竞争说明），
> 关掉 irq2（isr_en=0b1000）并**清掉它的挂起位**，保留 irq3 给第二次中断。
> 只用 r8 / r11，**不碰 r10**，也不碰 r1..r7 / r9 / r12..r15
>
> 注意 ack：新的 intr_ctrl 是「触发脉冲 + 挂起标志」两段式，irqs 只由
> 软件写 0x0c 清除。光关 isr_en 只能挡住新脉冲，不清已挂起的位 ——
> 不写 0x0c 的话 iret 之后 cpu 会立刻重入同一个中断。

### 原第 174–177 行

> ISR1 @0x2B0：关掉全部中断、清自己的挂起位，把证据写到 0x3F8，再 iret
> 只用 r8 / r11 / r14

## `test-instr/autotest/intr_cpu_tb.v`

### 原第 1–47 行

> intr_cpu_tb.v -- 【CPU 带中断测试】中断进入 + 中断返回(iret)（配合 intr_cpu.asm）
> 跑整个 SoC + 微码，tb 主动驱动 exti 制造中断；
> 重点是 CPU 侧：中断入口、iret_addr 返回地址、isr_running。
> （只测中断控制器本身的是另一套：intr_ctrl_tb.v + make intr_ctrl_tb）
>
> 用法：用同目录 run_intr_cpu.sh（汇编 + 编译 + 从仓库根运行），别单独跑 vvp。
>
> 与其它 tb 最大的不同：这里 tb 要**主动制造中断**。
> exti[] 经 irq_map.v 直连中断线（一位一个源）：exti[0]=INT0=irq2、
> exti[1]=INT1=irq3，所以：
> * 见到 mem[0x3F0] == 1（主程序配好中断控制器、设好日志指针后写的握手字）
> -> 拉高 exti[0]，制造第一次中断（irq2 -> ISR0 @0x280）
> * 见到 mem[0x3F4] == 1（主程序跑完 9 组编号、写完日志结束符后写的）
> -> 拉高 exti[1]，制造第二次中断（irq3 -> ISR1 @0x2B0）
> 用内存握手字而不是"猜 PC 数值"，程序一改布局 tb 也不用跟着改。
>
> 判据（核心是 iret 返回地址对不对）：
> 主程序做 9 组 "sw 编号到日志 / 指针 +4"，编号 1..9 预置在寄存器里；
> ISR0 把 0xAA 写到固定地址 0x3FC，ISR1 把 0xBB 写到固定地址 0x3F8。
> 正确结果 = "日志有结束符 0x7FF，且恰好是 1,2,...,9，每个一次"。
> 组内两条指令（sw / addi）任何一条被跳过或重跑，都会让编号缺一个或重一个：
> 少编号 -> iret 返回 +4（中间那条被跳过）
> 多编号 -> iret 返回 -4（某条被重跑）
> 编号乱 -> 返回地址算错
> 另外还数"数据区写事务"条数（ret-wr-cnt）：sw 是幂等的（写同一个值到同
> 一个地址看不出区别），但**重跑一次就会在总线上多出一次写事务**，所以这条
> 判据专门兜住"iret 返回 -4 且被重跑的是 sw"这种情况。
>
> ⚠ ISR0 的 marker **不在日志里**（2026-10-05 修）：原先 ISR0 是继续用主程序的
> r10 往日志里插 0xAA 的，那是个竞争 —— 一组是 `sw`/`addi` 两条，中断却可能
> 落在这一组的两条**之间**；此时 r10 还指着主程序刚写过的格子，ISR0 就把它
> 覆盖掉、再推进指针，于是主程序的编号永久丢失、日志里多出一个空洞。
> （实测：主程序 0x58 的 `sw r1` 已把 1 写进 0x300，中断在随后的边界被接受、
> iret_addr=0x5C 完全正确，但 ISR0 把 0x300 改成了 0xAA。）
> 现在 ISR0 写独立的 0x3FC，日志**只有主程序写**，不再有竞争。
>
> 工程上要提醒的一点：00-0-interrupted-ifetch 被 mcode_packer.py 排除在打包之外，
> 真正生效的是 mcode_ctrl_v2.v 里硬布线的 `ctrl_signal = 32'h00002003`。
> 所以中断进入阶段出问题时，先看那一句，而不是微码源文件。
>
> 输出：
> 每条: "  PASS/FAIL  <name>  <说明>"
> 汇总: "INTR_CPU SUMMARY: <pass>/7 PASS, <fail> FAIL"
> 结论: "INTR_CPU RESULT: PASS" / "INTR_CPU RESULT: FAIL (...)"
> run_intr_cpu.sh 以退出码 0/1 反映结论。

### 原第 66–72 行

> 数据区(0x300..0x3FF)期望的"写事务"条数。
> ⚠ tb 只数**低位 RAM** 的被写（req_addr[31:8] == 0x000003）：ISR1 那条
> `sw 0x3E0(r11)` 走的是 MMIO（r11 = 0xFFFF_F000 → 0xFFFF_F3E0），
> **不算**在数据区里。所以这里比条目数少 1。
> NID 个编号 + 日志结束符 + flag0 + flag1
> + ISR0 证据字 + ISR0 读到的 iret_addr 备份 + ISR1 证据字
> + landing 的重定向证据字

### 原第 127–131 行

> "被中断的 PC"的**独立观测**：走 CPU 的 PC 总线，不碰 iret_addr 寄存器。
> 用来和 ISR0 通过 MMIO 0x3E0 读到的值对拍（iret-read），这样就不必
> 把某个 PC 数值写死进 tb。只记第一次（ISR0 那次）；interrupt_pending
> 是被接受那一拍的单周期脉冲，且它组合依赖的 isr_running 现在是非阻塞
> 赋值，所以这一拍读 pc_pointing 没有同沿竞争。

## `test-instr/autotest/intr_ctrl_tb.v`

### 原第 1–55 行

> intr_ctrl_tb.v -- 【组件测试】中断控制器 intr_ctrl 的单元测试
> 只例化 intr_ctrl，不跑 CPU / 微码 / 汇编；直接打它的 req_* 握手口
> （CPU 带中断的测试是另一套：intr_cpu.asm + intr_cpu_tb.v + run_intr_cpu.sh）
>
> 为什么单独测：intr_ctrl 的职责是"把 irq_lines 变成 intr/intr_id/isr_entry"，
> 和 CPU 微码那一堆东西无关。直接驱动它的 req_* 握手口，可以把
> 「电平/边沿触发」「使能门控」「优先级编码」「向量表」「软件触发/清除」
> 一条条钉死，不受取指时序干扰。
>
> ── 被测语义：两段式「触发脉冲 + 挂起标志」 ────────────────────────────────
> * irq_trig : 每拍算出的触发脉冲。
> 电平源(trig=0)：线高 且 全局/单独使能 时，每拍为 1；
> 上跳沿源(trig=1)：只在线上跳那一拍为 1。
> * irqs     : 挂起标志，`irqs <= irqs | irq_trig` 累积。
> 只由 **软件写 0x0c**（写 1 清对应位）或复位清除。
> * intr = (irqs != 0)，intr_id 按 irqs 优先级编码。
>
> 由这两段式直接推出三条时序规则，本 tb 的每个用例都按它写：
> 1) 电平源一旦挂起，**撤线不会自动清**（这就是"挂起"的意义）；
> 2) 关掉 isr_en / isr_global_en 只是不再产生新脉冲，
> **不会清掉已经挂起的位**（见 mask-keep）；
> 3) 所以用例之间要显式清场，而且必须**先撤线/关使能再写 0x0c** ——
> 线还拉着的时候清完，下一拍又会被 irq_trig 置起来。
> clr_irqs() 就是第 3 条（写 0x0c = 0xFF 全清），用例开头几乎都会调它。
>
> ── 握手时序（从 intr_ctrl.v 读出来的，必须照它来）─────────────────────────
> * 数据更新逻辑是 `always@(posedge clk)` 且只在 `status==st_ready` 时干活。
> ★ 2026-10-02 单沿化改动：原来是 `always@(negedge clk)`，为了消掉
> "negedge 触发器 → posedge 触发器" 的半周期（cross-edge）关键路径，
> 整个数据块已挪到 posedge（见 intr_ctrl.v 文件头）。于是：
> - 写：posedge 拉 valid，**同一拍的 posedge** 就把数据写进去；
> - 读：**同一拍的 posedge** 锁存 req_rdata，比原先晚半个周期；
> 但按 agent/握手总线协议.md §读操作，契约是"req_done=1 期间
> req_rdata 稳定"，此改动不违约 —— 违约的是本 tb 原来在**同一个
> posedge 的 active region** 里就读 req_rdata（NBA 还没落地）。
> 所以 bus_rd 在读之前加 `#1`，等这一拍的 NBA 落地。
> * status 在 posedge clk 更新：st_ready→st_done 只要 req_valid。
> 一次事务仍是 3 拍：posedge 拉 valid → 同一拍 posedge 数据落地 + 见 req_done
> → 撤 valid → posedge status 回 st_ready。bus_wr / bus_rd 就是这个节奏；
> 按"组合握手"的直觉去驱动的话，数据逻辑会在 st_done 档空转，一个寄存器
> 都写不进去。
>
> ── 用法 ──────────────────────────────────────────────────────────────────
> make intr_ctrl_tb        # 编译 + 跑 + 判 PASS/FAIL，退出码 0/1
> 或手动（不依赖微码/汇编，任何目录都能跑）：
> iverilog -I rtl-design -g 2012 -s intr_ctrl_tb -o /tmp/intr_ctrl_tb.vvp \
> rtl-design/intr_ctrl.v test-instr/autotest/intr_ctrl_tb.v
> vvp /tmp/intr_ctrl_tb.vvp +vcd=/tmp/intr_ctrl.vcd
>
> 输出：
> 每条: "  PASS/FAIL  <name>  <说明>"
> 汇总: "INTRCTRL SUMMARY: <pass>/33 PASS, <fail> FAIL"
> 结论: "INTRCTRL RESULT: PASS" / "INTRCTRL RESULT: FAIL (...)"

### 原第 466–469 行

> ── 25) iret_glb_en：复位默认值 ──
> 前面 24 项从没碰过 0x3E4，应该还是复位值 —— **1**：iret 的语义是
> "返回之后中断是开的"，这就是"不写 0x3E4 的程序行为与从前完全一样"
> 的保证（能走到 iret 的程序，global_en 本来就是 1）。

### 原第 520–523 行

> ══ 31/32/33) 16 源优先级、4 位中断号、高位 W1C ══
> 选 irq3 与 irq11 两个"跨 8 位边界"的号：
> * 同高时必须是 3（号小者优先）；
> * 只剩 11 时 id 必须真的是 11（3 位 id 装不下 —— 这条专门守位宽）。

## `test-instr/autotest/iret_branch.asm`

### 原第 1–49 行

> iret_branch.asm -- 【iret 返回地址：分支生效后立即被中断】（配合 iret_branch_tb.v）
>
> 被测对象：
> cpu_2bus_ver.v 里 iret_addr 的采样条件：
> if(!interrupt_pending && !isr_running) iret_addr <= pc_pointing;
> iret_addr 是 pc_pointing 的"连续影子"，而它与 pcptr 的 data 在**同一个
> posedge** 上更新 —— 所以它恒定**滞后 PC 一拍**。
>
> 什么情况下这滞后会咬人：
> 中断只在 mpc==0（取指公操作的 step 0）被接受，那是**指令边界**。
> pcptr 只在"跳转生效"那一拍改写 PC，而分支/跳转的 PC 写入微指令恰好是
> 该指令的**最后一条微指令** —— 也就是说，mpc 紧接着就回到 0。
> 于是"分支之后立刻被中断"时，接受中断那一拍的 pc_pointing 已经变成跳转
> 目标，而 iret_addr 里留着的还是**上一拍的旧值 = fall-through 地址**。
> 结果：iret 返回到分支的 fall-through，分支等于没发生。
>
> 为什么用 `beq r0,r0,@self` 自循环来复现（而不是外部调时序）：
> 自循环体只有一条指令，所以**每一个**指令边界的前一条微指令都是这条分支，
> 也就是 PC 刚被改写的那一拍。
> -> 中断无论落在循环里的哪个周期，接受边界都必然紧跟在这条分支之后，
> 必然踩中那个窗口。不需要把 exti 的注入时刻和 CPU 周期对齐调参，
> 复现是确定性的。
>
> 观测：
> * 直接量：ISR 期间读 soc.cu.iret_addr（此时已冻结）
> 期望 = 0x200（分支自身的地址，因为目标就是自身）
> bug  = 0x204（fall-through）—— iret_addr 滞后一拍取到的旧值
> * 行为量：mem[0x3F8] 是 fall-through 侧才有的证据字
> 返回地址正确 -> 永远不执行 0x204，mem[0x3F8] 保持 0
> 返回地址错   -> 执行 0x204 的 `sw`，mem[0x3F8] = 0x0BAD
>
> 证据值取 0x0BAD 而不是 0xDEAD 是有意的：`li` 的 16 位立即数会**符号扩展**，
> 0xDEAD 的 bit15 = 1，存进去会变成 0xFFFFDEAD。这里要一个一眼能认的正数。
>
> 寄存器分工：
> r8  = 0x0BAD  fall-through 证据值（ISR 不许碰它）
> r9  = 0xFFFF_F000  intr_ctrl 基址
> r11, r12  ISR 内部临时用
>
> 数据地址：
> 0x3F8  fall-through 证据字
>
> 期望值（必须与 iret_branch_tb.v 一致）：
> check1 isr-entered  pc 到达过 0x300（中断确实进来了）
> check2 iret-addr    iret_addr == 0x200（不是 0x204）
> check3 no-fallthru  mem[0x3F8] != 0x0BAD（fall-through 没被执行）
> check4 isr-cleared  isr_running 回到 0（iret 正常退出，之后还能再中断）

## `test-instr/autotest/iret_branch_tb.v`

### 原第 1–35 行

> iret_branch_tb.v -- 【iret 返回地址：分支生效后立即被中断】（配合 iret_branch.asm）
>
> 这条测试专门盯 cpu_2bus_ver.v 的 iret_addr 采样时机：
>
> always@(posedge clk)
> else if (ce) if(!interrupt_pending && !isr_running)
> iret_addr <= pc_pointing;      // 连续影子
>
> iret_addr 与 pcptr 的 data 在同一个 posedge 更新，两者都取旧值 ——
> 所以 iret_addr 恒定**滞后 PC 一拍**。顺序执行时 PC 稳定好几个周期，
> 看不出来；但"跳转生效的那一拍"PC 变了，若中断恰好在紧随其后的指令
> 边界被接受，iret_addr 里留下的就是**跳转前的 fall-through 地址**。
>
> 为什么中断必然落在那个窗口（确定性，不需要调时序）：
> 程序在 0x200 上是 `beq r0,r0,@self`（跳到自身的无限自循环）。
> 自循环体只有这一条指令，而分支的 PC 写入微指令就是该指令的最后一条 ——
> mpc 紧接着回到 0。所以循环里**每一个**指令边界的前一拍都是"PC 刚被改写"。
> tb 只要在 CPU 进入循环后把 exti[0] 拉高，中断就必然踩中窗口。
>
> 判据：
> check1 isr-entered   pc 到达过 0x300：中断确实进来了（否则测试无意义）
> check2 iret-addr     ISR 期间 iret_addr == 0x200（bug 时为 0x204）
> check3 no-fallthru   mem[0x3F8] != 0x0BAD：0x204 的 sw 没被执行
> check4 isr-cleared   iret 之后 isr_running 回到 0：中断通路仍可用
>
> 说明：check 的 note 一律用 ASCII。`$display("%0s", <宽 reg>)` 打印多字节
> UTF-8 汉字会被截断成乱码（本仓库其它 tb 也有这个问题），这里不跟。
>
> 输出：
> 每条: "  PASS/FAIL  <name>  <说明>"
> 汇总: "IRET_BR SUMMARY: <pass>/4 PASS, <fail> FAIL"
> 结论: "IRET_BR RESULT: PASS" / "IRET_BR RESULT: FAIL (...)"
> run_iret_branch.sh 以退出码 0/1 反映结论。

### 原第 96–104 行

> 中断注入 + 观测
> 见到 CPU 进入 0x200 自循环后拉高 exti[0]（一直保持）；ISR 期间抓 iret_addr。
>
> ⚠ 抓 iret_addr 比 isr_running 上升**晚一拍**（用 isr_active 触发）。
> isr_active 是个纯保险：2026-10-05 之后 cpu_2bus_ver.v 的 isr_running
> 已经改成**非阻塞**赋值了，同沿去读不会再撞上 active 区的顺序问题；
> 而且 iret_addr 的寄存器本体也搬到了 intr_ctrl（见文件头）。
> 但这条 tb 正是用来守"捕获时机"的，晚一拍读到的还是同一个冻结值，
> 留一层缓冲不亏。

## `test-instr/autotest/jal-tb.v`

### 原第 1–31 行

> jal-tb.v —— jal 返回地址回写的回归测试
>
> 为什么要有这个 tb
> 仓库里**所有**程序都只用 `jal zero` 当跳转（往 r0 写 0 没有副作用），所以
> 2F-jal 的写回字丢掉整个 abus_sel 字段这个 bug（微码源里用了不存在的宏
> `abus_sel_dtmp`，预处理器不展开也不报错）在现有测试里**结构上就看不见**。
> 这个 tb 跑一支真的做函数调用的程序，把它堵上。
>
> 被测程序
> tops/dbg/prog/jal_call.s（仿真与板上共用同一份），把三件事写进 RAM：
> 0x1000 = r1（jal 存下来的返回地址）      期望 0x00000008
> 0x1004 = 0x11（执行流回到了调用点后面）    期望 0x00000011
> 0x1008 = 0x22（被调函数执行了）            期望 0x00000022
> 返回地址坏掉（r1 = 0）时，`jalr zero, r1, 0` 会跳回 0 重启，
> 于是 **0x1004 永远不会被写** —— 这一笔是二值判据，不依赖时序。
>
> 运行（或直接 make jal-tb）
> tools/assembler/bin/myrisc32-none-abi-as -i tops/dbg/prog/jal_call.s \
> -o /tmp/main.hex -f hex
> iverilog -D test -I rtl-design -s jal_tb -o /tmp/jal_tb.vvp <srcs> tbs/jal-tb.v
> cd <仓库根> && vvp /tmp/jal_tb.vvp
>
> * 程序走 virt_sram 的 /tmp/main.hex 约定，与其它 tb 一致；
> * -D test 必须带上：virt_sram 会先把 RAM 清零，否则程序没写过的字是 x，
> 判据就没意义了；
> * vvp 必须从仓库根跑：mcode_ctrl_v2.v 用 ./data/mcode_init.hex 相对路径。

## `test-instr/autotest/jmp.asm`

### 原第 1–35 行

> jmp.asm -- jal / jalr 单独测试（每条各测一次）
>
> 为什么单独测：这两条是"写链接寄存器 + 同时改 PC"的指令，也是还没改造的
> 9 条里的两条。它们的返回地址和跳转目标都取决于"执行指令体时 PC 取哪个值"，
> 必须单独把它们钉死。
>
> 观测手段（全程不用任何分支指令，也**不用 nop**）：
> * r5  / r9   : jal / jalr 写入的**链接地址**，tb 直接读寄存器堆比对；
> * r11 / r14  : 两条指令各自"跳转目标"上的证据值（能跳过去才算对）；
> * r6  / r10  : 两条指令各自"返回点"上的证据值（能回来才算对）；
> * r12 / r8   : 两个陷阱格，正常流程绝不能落到这里（期望 0）；
> * r15 = 0xAA : 全部跑完的 marker，tb 见到它才采样。
>
> 返回手段：目标处用 `jalr r0, <链接寄存器>, 0` 跳回来。链接寄存器要是错的，
> 流程会乱跑 —— tb 超时后仍然全量采样，把实际寄存器值原样打印出来。
>
> 地址布局（每条 4 字节；期望值必须与 jmp_tb.v 一致）：
> 0x000  addi  r1, r0, 0x100     r1 = jalr 的目标地址
> 0x004  jal   r5, r0, @jal_land 期望 r5  = 0x008，跳到 0x020
> 0x008  addi  r6, r0, 0x0A1     [jal 返回点]
> 0x00C  jalr  r9, r1, 0         期望 r9  = 0x010，跳到 0x100
> 0x010  addi  r10, r0, 0x0A2    [jalr 返回点]
> 0x014  addi  r15, r0, 0x0AA    marker：两条都跑完了
> 0x020  addi  r11, r0, 0x0B1    [jal 目标]
> 0x024  jalr  r0, r5, 0         用 r5 里的链接地址返回 0x008
> 0x028  addi  r12, r0, 0x0BAD   陷阱：没返回 / 返回算错会落到这里
> 0x100  addi  r14, r0, 0x0B2    [jalr 目标]
> 0x104  jalr  r0, r9, 0         用 r9 里的链接地址返回 0x010
> 0x108  addi  r8, r0, 0x0BAD    陷阱：没返回 / 返回算错会落到这里
>
> 汇编器约定（已实测）：`jal rd, rs1, @label` 里的 @label 回填成 S - P
> （目标地址 - 本条指令地址），不带 -4；所以硬件侧必须拿"本条指令的地址"
> 去加，也就是 past_pc，而不是已经 +4 过的 pc。

## `test-instr/autotest/jmp_tb.v`

### 原第 1–20 行

> jmp_tb.v -- jal / jalr 单独测试台（配合 jmp.asm）
>
> 用法：用同目录 run_jmp.sh（汇编 + 编译 + 从仓库根运行），别单独跑 vvp。
>
> 工作方式：
> 1. 上电前把 jmp.asm 的 hex 预装进 SoC 的 virt_sram（先整块清零）。
> 2. 释放复位，等 r15 == 0xAA（jmp.asm 末尾写的 marker）。
> 3. **无论是否等到 marker 都全量采样并打印** —— 这两条指令一旦链接地址或
> 跳转目标算错，流程会乱跑，此时超时反而正是证据，不能直接放弃。
> 4. 采样全部来自寄存器堆 soc.cu.rf.u_ram.mem[]（不需要存储器）。
>
> 波形：+vcd= 指定路径（run_jmp.sh 传 build/jmp.vcd），只导关键信号。
>
> 输出：
> 每条:  "  PASS  <name>  <tag> got=0x... [exp=0x...]"
> 汇总:  "JMP SUMMARY: <pass>/9 PASS, <fail> FAIL"
> 结论:  "JMP RESULT: PASS" 或 "JMP RESULT: FAIL (...)"
> run_jmp.sh 以退出码 0/1 反映结论。

## `test-instr/autotest/led_flow_tb.v`

### 原第 1–24 行

> led_flow_tb.v -- 端到端：跑整个 SoC + 微码，看 C 版流水灯**真的**在引脚上流动
>
> bash test-instr/autotest/run_led_flow.sh        <- 用这个，别单独跑 vvp
>
> 判据（全是"物证"，不信程序自报）
> 1. ODR[3:0] 的**变化序列**必须是 0xE -> 0xD -> 0xB -> 0x7 -> 0xE ...（首尾相接）
> —— 这就是"第 0/1/2/3 颗轮流亮"，因为低电平点亮，0xE 只有 bit0 是 0。
> 2. ODR[7:4] 必须**恒为 0**（gpio[7:4] 是 LCD_DEN 和 I2S 三根线，流水灯不该搅它们）。
> 3. 每颗灯的驻留拍数必须**一致**（容差 100 拍）—— 卡的是"节奏是常数、
> 没有漂移"，不是"逐拍一样"：回卷那一颗要多走两条指令，实测多 29 拍。
> 4. 全程**一次总线违规都不能有**（写错地址会静默成功，所以必须显式盯 perr）。
>
> 为什么用两个 DLY_INNER 跑两遍
> 驻留 = DLY_OUTER * (A + DLY_INNER * C)，A 是外层固定开销、C 是内层每次的拍数。
> 单跑一遍只能拿到 (A + DLY_INNER*C)，A 和 C 分不开；跑两遍取**斜率**就得到
> C，再代回去得到 A。有了这两个数，板上的 27MHz 时间才是**算出来的**，
> 而不是"看着差不多"。run_led_flow.sh 负责跑两遍并做这道题。
>
> 输出：DWELL_CYCLES=<每颗灯驻留拍数>（脚本按行抓这个）
> 结论行 LED_FLOW RESULT: PASS/FAIL，退出码 0/1

### 原第 145–149 行

> 3. 驻留拍数一致（dwell[0] 是复位 0 -> 第一次写，是半截的，跳过）
> 容差 100 拍：回卷那一颗要多走 `li a0,1` + `mv a2,a0` 两条指令，
> 实测比别的多 ~29 拍。相对 ~23000 拍是 0.13%，眼睛完全看不出来，
> 但"必须**完全相等**"就成了错的判据 —— 这里卡的是"节奏是常数、
> 没有漂移或随机抖动"，不是"逐拍一样"。

## `test-instr/autotest/link2_asm.s`

### 原第 1–21 行

> link2_asm.s -- 【跨目标文件链接】测试的**汇编半边**（配合 link2_c.c）
>
> bash test-instr/autotest/run_link2.sh        <- 用这个
>
> 这个文件**单独**汇编成 link2_asm.mo，和 C 编出来的 link2_c.mo 由 ld 链在
> 一起。它要证明两件事：
>
> 1. 汇编定义的符号，只要手写 `.globl`，C 侧就调得到（asm_helper）。
> 2. C 定义的函数，**不手写任何东西**也调得到（c_callback）—— 这靠的是
> qbe 后端补发 `.globl`（本次修复）。回退那个修复，这里立刻报
> `错误：link2_asm.mo:N 未定义符号 'c_callback'`。
>
> 操作数写法：本仓库汇编器两种风格都收，**顺序不一样**（parser.c:517-610）：
> RISC-V 风格（推荐，本文件用）： lw rd, imm(rs1) / sw rs2, imm(rs1)
> 传统风格（qbe 生成的那种）：   lw rd, rs1, imm / sw rs1, rs2, imm
> 注意 store 那两行：括号形式是"数据在前"，三操作数形式是"**基址**在前"。
>
> 寄存器用 ABI 别名（parser.c 的 parse_reg 走 abi_reg_lookup）：
> a0 = r4（第 1 个参数 / 返回值）   ra = r1   sp = r2

## `test-instr/autotest/link2_c.c`

### 原第 1–36 行

> link2_c.c -- 【跨目标文件链接】测试的 C 半边（配合 link2_asm.s）
>
> bash test-instr/autotest/run_link2.sh        <- 用这个
>
> 这个测试盯的是工具链里一条**曾经完全不通**的路径：把 C 和手写汇编
> **分别汇编成两个 .mo**，再由 ld 链在一起。
>
> 为什么曾经不通
> qbe 的 myrisc32 后端给函数标签**不发 `.globl`**（见
> myrisc32/emit.c 的 myrisc32_emitfn()）。而链接器的可见性规则是
> "本 .o 的符号全可见，别人的**只认 global**"（ldcore.c 的 find_symbol）。
> 于是"C 里定义、汇编里引用"的函数，在汇编那个 .o 看来是未定义符号 ——
> `ld` 直接报 `错误：xxx.mo:N 未定义符号 'c_callback'`。
>
> 对照：数据定义走 qbe 核心的通用 emitlnk()，那里**一直有**
> `if (l->export) fprintf(f, ".globl ...")`（qbe-1.2/emit.c:55）。
> 只有函数这条自己手写的路径漏了。修法就是把同样的判断补上。
>
> 顺带修的：crt0 的 `_start` 也标成 `.globl`。因为 `ld -e` 查符号用的是
> `find_symbol(..., self=0, ...)`，即"**0 号 .o** 的全部符号 + 其它 .o 的
> global" —— 不标 global 的话，谁排第一会决定 -e 能不能找到入口。
>
> 双向都要跨 .mo（这是本测试的全部意义）
> main -> asm_helper   : 汇编定义、C 调用  -> 靠 link2_asm.s 里手写的 .globl
> asm_helper -> c_callback : C 定义、汇编调用 -> 靠**本次修复**自动发的 .globl
> 只测一个方向是不够的：只测前者的话，把修复回退掉测试照样过。
>
> 期望结果（tb 按这些值判）：
> mem[0x100] = 0x1111    main 跑到了
> mem[0x101] = 0x1106    asm_helper(5) 的返回值
> mem[0x102] = 6         汇编透传给 c_callback 的实参
> mem[0x103] = 0x2222    全部做完

## `test-instr/autotest/link2_tb.v`

### 原第 1–29 行

> link2_tb.v -- 端到端：**跨目标文件链接**的 C 和汇编，真的能互相调用
>
> bash test-instr/autotest/run_link2.sh        <- 用这个，别单独跑 vvp
>
> 判据（全看内存里的"物证"，不信程序自报）
> mem[0x100] = 0x1111   C 的 main 跑到了
> mem[0x101] = 0x1106   asm_helper(5) 的返回值
> = ((5+1) + 0x100) + 0x1000
> ^c_callback  ^汇编加的标志
> —— 这一格同时证明了 **C -> 汇编 -> C 两次跨 .mo 调用
> 都真的执行了**，而且实参和返回值都没被吞掉
> mem[0x102] = 6        汇编透传给 c_callback 的实参（证明实参跨 .mo 传对了）
> mem[0x103] = 0x2222   结束标志，没它说明程序卡住了
> 全程 0 次总线违规（写错地址是"静默成功"，必须显式盯）
>
> 为什么这一格能同时证明两件事
> 0x1106 这个数**只能**由两条路径都走通才凑得出来：
> 0x106 = 6 + 0x100   <- c_callback 必须真的被汇编调到
> +0x1000             <- 汇编里的加法必须真的执行
> 任何一段没执行，值都对不上。
>
> 输出：每条 "  PASS/FAIL  <name>  <说明>"
> 汇总 "LINK2 SUMMARY: <pass>/<total> PASS, <fail> FAIL"
> 结论 "LINK2 RESULT: PASS" / "LINK2 RESULT: FAIL (...)"
> run_link2.sh 以退出码 0/1 反映结论

## `test-instr/autotest/mem.asm`

### 原第 1–20 行

> mem.asm -- lui / lw / lbu / sw / sb 单独测试（每条一次）
>
> 为什么单独测：这 5 条的微码刚改（去掉各自的 end_instruct），而且它们要碰内存。
> * lui / lw / lbu：结果落寄存器，tb 直接读寄存器堆。
> * sw / sb：tb 直接读内存验证，**不依赖 lw 反过来读**，避免互相掩盖。
> * lw / lbu 的输入用预置数据（见文件末尾 .org 0x200），不依赖 sw。
>
> 设计约束（和前面几套测试一致）：
> * 不用分支 / jal / jalr / iret（那些还没改）；
> * 只用 addi + nop + 被测的 5 条；
> * 结束标志：r15 = 0xAA（marker），tb 见到再采样。
>
> 期望值（必须与 mem_tb.v 一致）：
> lui  r3, 0x000F  -> r3            = 0x0000F000   (imm << 12)
> lw   r4, 0x200   -> r4            = 0x11223344   (预置字)
> lbu   r5, 0x204   -> r5            = 0x0000005A   (预置字节, 零扩展)
> sw   r6, 0x300   -> mem[0x300]    = 0x00001234
> sb   r7, 0x304   -> mem[0x304]    = 0x000000A5

## `test-instr/autotest/mem_tb.v`

### 原第 1–21 行

> mem_tb.v -- lui / lw / lb / sw / sb 单独测试台（配合 mem.asm）
>
> 用法：用同目录 run_mem.sh（汇编 + 编译 + 从仓库根运行），别单独跑 vvp。
>
> 工作方式：
> 1. 上电前把 mem.asm 的 hex 预装进 SoC 的 virt_sram（先整块清零）。
> 2. 释放复位，等 r15 == 0xAA（mem.asm 末尾写的 marker）。
> 3. 采样：
> lui/lw/lb  -> 读寄存器堆 soc.cu.rf.u_ram.mem[]
> sw/sb      -> 读内存 soc.mem.ram.mem[]（不经过 lw，避免互相掩盖）
> 4. 与期望值比对。
>
> 波形：+vcd= 指定路径（run_mem.sh 传 build/mem.vcd），只导关键信号。
>
> 输出：
> 每条:  "  PASS  <name>  <tag> got=0x... [exp=0x...]"
> 汇总:  "MEM SUMMARY: <pass>/5 PASS, <fail> FAIL"
> 结论:  "MEM RESULT: PASS" 或 "MEM RESULT: FAIL (...)"
> run_mem.sh 以退出码 0/1 反映结论。

## `test-instr/autotest/mul32_tb.v`

### 原第 1–29 行

> mul32_tb.v -- 【组件测试】multiplier_32 的 64 位积对不对
>
> 为什么单独测：ISA 层面的 `mulu` / `muliu` **只取积的低 32 位**
> （1B-mulu / 06-muliu 的微码都只用 alu_op_mulul），所以 64 位积的高半部分
> 错了，run_muldiv.sh 那 6 项**一个都抓不到**。
>
> 而 alu.v 的 OP_MULH（get_result = mtpl_product_high）一度是取高半部分的出口 ——
> **2026-10-18 已删除**（那个码位回收给 SEXT16，见 alu.v 头注释），所以现在
> ISA 根本到不了高半部分。这里仍把两个半部分分开统计：mul32 模块本身保留了
> 高 32 位输出（将来加 mulhu 类指令要用），坏掉必须当场可见。
>
> 实测历史（2026-10-05）：
> 修之前：低 32 位 0 次错，高 32 位 307 个向量里错 133 次（43%）。
> 根因：mul32.v 的 `{prod_hi + multiplicand, prod_lo}` 是 32 位加法、丢进位，
> 而移位加乘法需要 65 位 {C,A,Q} 一起右移。
>
> 用法：
> make mul32_tb        # 编译 + 跑 + 判 PASS/FAIL
> 或手动（不依赖汇编器/微码，任何目录都能跑）：
> iverilog -g2012 -s mul32_tb -o /tmp/mul32_tb.vvp \
> rtl-design/mul32.v test-instr/autotest/mul32_tb.v
> vvp /tmp/mul32_tb.vvp
>
> 输出：
> 每个错例一行（最多 12 条），然后一行汇总
> 汇总: "MUL32 SUMMARY: <n> 个向量, 低 <l> 错, 高 <h> 错"
> 结论: "MUL32 RESULT: PASS" / "MUL32 RESULT: FAIL (...)"

## `test-instr/autotest/muldiv.asm`

### 原第 1–21 行

> muldiv.asm -- 乘除法单独测试（6 条指令，每条各测一次）
>
> 目的：把 6 条乘除指令从 19 条 I/R 回归里拆出来单独跑，方便定位/修复
> 「指令体不等 alu_done 就复位 mpc」的问题。
>
> 设计：
> * 输入 r1 = 20, r2 = 6
> * 每条指令把结果写进一个**互不覆盖**的寄存器（r3..r8），程序不写内存，
> 因此不涉及 sw / 顺序执行被吞拍那些干扰。
> * tb 固定跑若干拍后直接读寄存器堆（soc.cu.rf.regs[3..8]）比对。
> * 末尾的自旋只是兜底，tb 不依赖它（分支现在未必可靠）。
>
> 序号 -> 指令 -> 目标寄存器 -> 期望值（见 muldiv_tb.v）：
> 0  muliu  r3  20 * 6 = 120
> 1  diviu  r4  20 / 6 = 3
> 2  remiu  r5  20 % 6 = 2
> 3  mulu   r6  20 * 6 = 120
> 4  divu   r7  20 / 6 = 3
> 5  remu   r8  20 % 6 = 2

## `test-instr/autotest/muldiv_tb.v`

### 原第 1–19 行

> muldiv_tb.v -- 乘除法单独测试台（配合 muldiv.asm）
>
> 用法：用同目录 run_muldiv.sh（汇编 + 编译 + 从仓库根运行），别单独跑 vvp。
>
> 工作方式：
> 1. 上电前把 muldiv.asm 的 hex 预装进 SoC 的 virt_sram（先整块清零）。
> 2. 释放复位，固定跑 CYCLES 拍（默认 3000，可 +cycles= 覆盖）。
> 3. 直接读寄存器堆 soc.cu.rf.u_ram.mem[3..8]，与 expected[] 比对。
> —— 不走内存/不依赖 sw，也不依赖程序能自旋，尽量少引入干扰。
>
> 波形：+vcd= 指定路径（run_muldiv.sh 传 build/muldiv.vcd），只导关键信号。
>
> 输出：
> 每条:  "  PASS  <name>  r<N> got=0x... [exp=0x...]"
> 汇总:  "MULDIV SUMMARY: <pass>/6 PASS, <fail> FAIL"
> 结论:  "MULDIV RESULT: PASS" 或 "MULDIV RESULT: FAIL (...)"
> run_muldiv.sh 以退出码 0/1 反映结论。

## `test-instr/autotest/owner_tb.v`

### 原第 1–26 行

> owner_tb.v -- 【组件测试】北桥的所有权 mux + 违规通道 + bus_ctrl_reg
>
> 测什么（doc/dma-design.md §5.4 / §7.2 / §7.3）
> 北桥现在是「两个主机口 + 十一个设备端口 + 每端口 2:1 所有权 mux」。
> 本 tb **绕开 CPU**，直接以两个总线主机的身份驱动 h0 / h1，所以能精确
> 指定"谁在什么时候访问哪个设备"，做 CPU 级联测做不到的用例：
>
> * OWN 的复位值、可写位掩码、以及"恒 CPU"的五个设备真的钉死
> * CPU 撞 DMA 的设备 / DMA 撞 CPU 的设备 —— 两条违规路径
> * **违规绝不能拉停**：被拒的主机必须拿到 done=1/rdata=0，而不是干等
> * 被违规拒绝时，设备端口**不发 valid**（设备没被碰过）
> * PERR 粘滞 + W1C，且写 OWN 不会顺手清 PERR
> * owner 锁存（§7.2）：事务在飞时改 OWN 不能撕裂事务
>
> 设备怎么搭
> d0 block0 / d1 data1 用**真的** ram_win_adapter（有真实延迟，才能测锁存）
> d9 用**真的** bus_ctrl_reg（OWN/PERR 就是它的）
> d2-d8 用本文件里的 dev_stub（记录"有没有被碰过"+"最后一次写的数据"）
>
> 运行
> bash test-instr/autotest/run_owner.sh

### 原第 597–600 行

> dev_stub -- 记录"有没有被碰过 / 最后写的是什么"的极简从机
> 用来验证"被违规拒绝时设备端口不发 valid"。

## `test-instr/autotest/pic_probe.c`

### 原第 1–20 行

> pic_probe.c -- 【探针】给 run_pic.sh 用：C 工具链生成的是不是 PC 相对代码
>
> 这个程序**故意只用三类东西**，因为它们覆盖 loadaddr() 的三个调用点：
> counter  普通全局变量（读写）        -> emit.c 的 Ostorew / Oloadw
> msg      只读字符串（取地址 + 逐字节读）-> Oloadsb
> table[]  带初值的全局数组（常量下标）  -> loadcon(CAddr) + 偏移
>
> ⚠ **故意不用**文件作用域初始化的指针（`char *tbl[] = {..}` 这种）。
> 那类写法会被 qbe 核心的 emitdat() 发成 `.quad sym`，也就是**绝对**地址 ——
> 它和"位置无关"是矛盾的（真实 RISC-V 靠动态装载器搬 .data.rel.ro 修它，
> 而我们没有装载器）。**汇编器现在会硬报错拦住它**，不是静默产 0。
> 详见 test-instr/autotest/README.md 的「PIC 的边界」。
>
> ✅ `long long` 全局量（会发成 `.quad <常数>`）**是可以用的** —— 那是常量不是
> 符号。`.quad`/`.short`/`.balign` 的支持与字节序在
> tools/assembler/test/test_runner.sh 的 test_data_directives 里。
>
> MMIO 用的是常量指针（宏），不涉及符号取址 —— 和 boot/main.c 一个写法。

## `test-instr/autotest/ram_win_tb.v`

### 原第 1–21 行

> ram_win_tb.v -- 单独测试 wide_ram + ram_win_adapter
>
> 测试策略（三层，互相独立）
> ① wide_ram 单独：字节选通语义（写哪个字节、读回什么）
> ② 黄金模型：tb 里的字节数组 gold[]，按"窗口语义"手写期望值
> read  : window = {gold[a+3], gold[a+2], gold[a+1], gold[a]}   (小端)
> write : be[k]=1 时 gold[a+k] = wdata[8k+7:8k]
> ③ 对拍旧实现：同一组激励同时打给 ram_win_adapter(新) 和
> legacy/handshake_bus_ram_64K.v(旧, 字节串行；已移入 legacy)
> 两者是**独立实现**，读回窗口必须逐位相同 —— 这才叫"语义等价"
>
> 覆盖
> * 对齐/非对齐(off=0..3) × 字/单字节/多字节使能 × 读/写
> * 地址扫描：多组基址 × 4 个偏移 × 5 种字节使能
> * 边界：跨字（非对齐字访问会横跨两个字）
>
> 用法：bash run_ramwin.sh

### 原第 56–60 行

> 参考：仓库里现有的字节串行实现（同一组激励）
> 注意：它的 status 是 negedge 更新且没有复位逻辑，靠 first negedge 的
> default 分支回到 st_ready；所以测试要等复位后再开始。

## `test-instr/autotest/repro_tb.v`

### 原第 1–23 行

> repro_tb.v -- 「循环被中断提前打断」的最小复现：在仿真里拿到地面真相
>
> bash test-instr/autotest/run_repro.sh
>
> 跑 threads/repro_sim.c（C 的 busy_wait + threads/kernel.s 的调度器），
> 结果不走串口，直接读 RAM 里的 R[] / g_snap[] / g_memctr。
>
> 为什么要仿真这一份
> 板上量到：**同样的循环，中断关着时完全线性（65 拍/圈），中断一开就乱**
> （跑不到指定圈数，圈数还是随机的）。汇编、编码、ABI 都逐条核过，没错。
> 仿真能给出**每一条指令的 PC 轨迹**，把"到底哪一步把执行流带偏"钉下来。
>
> 符号地址由 runner 用 +R= / +SNAP= / +TICK= / +MEM= 传进来（链接一改就变，
> 写死在 tb 里必然过期）。
>
> 输出
> build/repro_trace.log   PC 轨迹：cyc,pc,opcode,isr_running,mpc,g_tick,
> isr_global_en,irqs,isr_en,iret_addr
> 控制台                  R[] / g_snap[] 实测值 + 判定

## `test-instr/autotest/rtl_srcs.sh`

### 原第 2–28 行

> rtl_srcs.sh -- CPU 级 autotest 共用的 RTL 源文件清单（**唯一一份真相**）
>
> 为什么要有这个文件
> 这份清单原来在 11 个 run_*.sh 里**逐字抄了 11 遍**。于是 gpio_reg.v 从
> rtl-design/ 移到 devices/ 的那一刻，11 个 runner 一起挂，而报错只是
> iverilog 的 "No such file or directory"（指不到"清单抄了 11 份"这个根因）。
> 现在只有这一份：挪文件 / 改内存图只需要改这里。
> （根 Makefile 的 rtl_srcs 是另一份 —— 那份给板级构建/综合用，含板级顶层与
> 仿真专用模型；这份只给 CPU 级 tb 用，见下面的差异说明。两边改动要一起看。）
>
> 与根 Makefile 的 rtl_srcs 差在哪
> * **不含** devices/std-uart/*、devices/fifo/*、devices/virt-usart-term/*：
> soc_v2.v 只在 `ifdef USE_USART` / `ifdef DBG` 时才例化它们，而这些 runner
> 都不定义那两个宏。哪天某个 runner 要用片上串口，自己把文件追加到
> `srcs` 里（参考 run_uart.sh），**不要**把宏打开半截。
> * 不含板级顶层、不含 testbench。
>
> 用法（runner 里，$ROOT 必须先算好）
> . "$DIR/rtl_srcs.sh"                  # 定义数组 RTL_SRCS
> iverilog ... "${RTL_SRCS[@]}"
>
> 路径全是绝对路径（用 $ROOT 拼），所以不依赖 runner 的当前目录。

## `test-instr/autotest/run.sh`

### 原第 2–14 行

> run.sh -- I/R 型指令微码回归测试一键入口
>
> bash test-instr/autotest/run.sh
>
> 做三件事：
> 1. 用仓库自带汇编器把 test_ir.asm 汇编成 hex
> 2. 用 iverilog 编译 tb.v + rtl-design/*.v（-D test -D USE_MULDIV）
> 3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
>
> 退出码：0 = 全部 19 条通过；1 = 有失败/超时/编译错误
> 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）

### 原第 25–29 行

> 汇编器的 bin/ 不进版本库，而且源码改动会改变它接受的语言：lexer.c 修好之后
> "-0x800" 这种负十六进制字面量才可用，而新内存图（doc/dma-design.md §3）的
> 程序全靠这种写法。这里无条件 make 一次 —— 已是最新时几乎零开销，改了源码
> 就自动重编。不这么做就会出现"改了 lexer.c 却拿旧二进制去汇编"，
> 失败信息完全指不到真正的原因。

## `test-instr/autotest/run_auipc.sh`

### 原第 2–28 行

> run_auipc.sh -- 【auipc 取的是本条指令的地址】一键入口
>
> bash test-instr/autotest/run_auipc.sh
>
> 与 run_iret_branch.sh 同一套流程，换成 auipc.asm + auipc_tb.v：
> 1. 汇编 auipc.asm
> 2. iverilog 编译 auipc_tb.v + rtl-design/*.v（-D test -D USE_MULDIV）
> 3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
>
> 这条测试盯的是 09-auipc 微码里的 `abus_sel_past_pc`（bus 13 = 本条指令地址）。
> 写成 `abus_sel_pc`（bus 4 = 下一条取指地址）照样能编译、大部分程序也看不出，
> 但每条 auipc 都偏 4 字节。三个见证字里有**两个**能抓到它：
> mem[0x100] == 0x40（写成 bus 4 得 0x44）
> mem[0x108] == 0xFFFFF048（写成 bus 4 得 0xFFFFF04C）
>
> 另外两项覆盖汇编器/链接器的 **PC 相对配对**（`auipc rd, @sym` + `addi rd, rd, @sym`）：
> mem[0x10C] == 0x800（@target，正位移，跨 4KB 页）
> mem[0x110] == 0x58 （@symref，往回指，负位移）
> 那一对的三条硬校验（必须相邻 / 必须挂在 auipc 上 / 符号与 addend 一致）在
> tools/assembler/test/test_runner.sh 的 test_auipc 里，这里不重复跑。
>
> 退出码：0 = 5 项检查全过；1 = 有失败/超时/编译错误
> 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
> build/auipc.vcd   波形（含 pc_pointing / past_pc / mc_mpc / alu_res）
> build/auipc.log   运行日志

## `test-instr/autotest/run_blink2.sh`

### 原第 2–25 行

> run_blink2.sh -- 两个线程、两颗 LED、不同间隔：从 C 一路跑到 ODR 引脚
>
> bash test-instr/autotest/run_blink2.sh
>
> 它验的是整条链：cproc -> qbe -> 汇编器 -> **ld 链两个目标文件** -> 微码 CPU
> -> 定时器中断 -> 上下文切换 -> 北桥 -> gpio_reg.odr0 -> LED
>
> 和别的 run_*.sh 最大的不同：**程序由两个 .mo 链成**
> threads/blink2.c  ->  blink2.mo   （crt0 + main + sched_switch + 任务体）
> threads/kernel.s  ->  kernel.mo   （sched_entry / sched_start / restore_tail）
> ld 把两个链在一起。这条路径在本仓库**曾经完全不通**：
> * qbe 后端给函数标签不发 .globl  -> C 的函数在汇编那个 .o 里未定义
> * 汇编器 pass1 的指令跳读把 "指令后面的 .globl" 当操作数吃掉
> -> 汇编自己声明的 .globl 也失效（`jal` 下一行的 `.globl sched_entry`）
> 两者都已修（见 myrisc32/emit.c 与 assembler/src/lexer.h 的 IS_DIRECTIVE）。
> 本脚本就是这条路径的回归。
>
> 时间被压缩：板上一时间片 = 1ms（27000 拍），仿真里用 -D 改成 200 拍，
> 否则跑几个翻转就是几千万拍。**这份 C 源码就是上板那一份**，只是多了 -D。
>
> 退出码：0 = BLINK2 RESULT: PASS；1 = 编译/汇编/链接/仿真失败或有 FAIL

### 原第 37–46 行

> 仿真参数：圈数压小（delay_loops 在仿真里约 70 拍/圈），时间片 200 拍。
> ⚠ 比值必须是 2:1 —— blink2_tb.v 钉的就是这个比值，不是绝对拍数。
>
> ⚠⚠ **必须带 -DUART_NO_TX**：rtl_srcs.sh 这份清单**不含 devices/std-uart/**
> （soc_v2.v 只在 `ifdef USE_USART` 时才例化它，而这些 runner 都不定义那个宏）。
> 于是 UART_STAT 落到北桥的未译码空洞、读回恒 0 ——
> `uart_putc` 里的 `while (!(UART_STAT & TX_READY))` **永远出不来**，
> task0 在第一次 uart_report() 就死住，灯只翻一次。
> （这就是这套 tb "从来没绿过"的真正原因 —— 不是 LED 节奏不对。）
> 带上 UART_NO_TX 后 uart_* 全变成空操作，程序才真的在跑。

## `test-instr/autotest/run_br.sh`

### 原第 2–16 行

> run_br.sh -- 6 条条件分支单独测试一键入口
>
> bash test-instr/autotest/run_br.sh
>
> 与 run_jmp.sh 同一套流程，换成 br.asm + br_tb.v：
> 1. 汇编 br.asm
> 2. iverilog 编译 br_tb.v + rtl-design/*.v（-D test -D USE_MULDIV）
> 3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
>
> 退出码：0 = 12 项检查全过；1 = 有失败/超时/编译错误
> 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
> build/br.vcd   波形
> build/br.log   运行日志

### 原第 27–31 行

> 汇编器的 bin/ 不进版本库，而且源码改动会改变它接受的语言：lexer.c 修好之后
> "-0x800" 这种负十六进制字面量才可用，而新内存图（doc/dma-design.md §3）的
> 程序全靠这种写法。这里无条件 make 一次 —— 已是最新时几乎零开销，改了源码
> 就自动重编。不这么做就会出现"改了 lexer.c 却拿旧二进制去汇编"，
> 失败信息完全指不到真正的原因。

## `test-instr/autotest/run_breath.sh`

### 原第 2–21 行

> run_breath.sh -- 端到端（**C 版**）：C 程序生成波形数组，DMA 搬到 GPIO 做呼吸灯
>
> bash test-instr/autotest/run_breath.sh
>
> 它验的是整条链：C 工具链（cproc → qbe → 汇编器）→ 微码 CPU → 北桥
> → DMA（cyclic + done 当节拍）→ GPIO 引脚上的波形。
>
> 为什么仿真里要把 HOLD 调小
> 板上 HOLD=125（一级亮度 ≈16ms），一轮呼吸 127 级 ≈ 2.0 秒。
> 要在仿真里跑完整一轮就是 2700 万拍 —— 能跑，但没必要：判据全部是
> **相对量**（占空比、每级写事务数），HOLD/SLOTS 只影响一级有多长，
> 不影响"升上去再降下来"这个形状。所以默认缩成
> SLOTS=64 / DUTY_STEP=4 / HOLD=4（16 级亮度，一级几千拍），跑得快得多。
> 想按板上的参数跑：
> SIM_SLOTS=256 SIM_HOLD=125 bash test-instr/autotest/run_breath.sh
>
> 退出码：0 = BREATH RESULT: PASS；1 = 编译/汇编/仿真失败

### 原第 84–87 行

> ⚠ 不要用 stdbuf：oss-cad-suite 是 appimage，它加载的 libstdbuf.so 要
> GLIBC_2.38，而 appimage 自带的 libc 更旧，直接报错跑不起来。
> vvp 的输出是块缓冲的，跑完才刷盘 —— 日志里看不到中间进度是正常的，
> 卡死由 tb 里的 STALL_CYC 判据兜底（不会真的挂住）。

## `test-instr/autotest/run_c_ops.sh`

### 原第 2–31 行

> run_c_ops.sh -- 新 ISA 指令（lbu/lb/lhu/lh/sh/srai/sra/sextb/sexth）的一键回归
>
> bash test-instr/autotest/run_c_ops.sh
>
> 背景
> 2026-10 给 ISA 补了硬件指令，后端从"软件合成"改成"直接发指令"：
> * lbu / lb ：字节零扩展 / 符号扩展（原 lb 改名 lbu，编码不变）
> * lhu / lh ：半字零扩展 / 符号扩展
> * sh       ：半字写
> * srai/sra ：算术右移（立即数 / 寄存器移位量）
> * sextb/sexth：独立 8/16→32 符号扩展
> * andi/ori/xori（2026-10-18 晚）：逻辑立即数（复用 AND/OR/XOR + sximm16）
>
> 这些都是"**能编过但可能算错**"的地方，所以本测试是**跑仿真核对数值**，
> 不是只看编译是否成功。
>
> 它验的是
> 1. cproc → qbe → 汇编器 → 链接 全链条能过（补丁不把老代码搞坏）；
> 2. SSA 里**确实出现** loadsh / extsh / loadsb / extsb / sar（防止 C 被
> 常量折叠成空测试）；
> 3. asm 里出现 andi/ori/xori（常量逻辑真的走了立即数形式）；
> 4. 整机仿真里 27 个结果字全对（判据表见 c_ops_probe.c 头部）。
>
> 退出码：0 = 全过；1 = 有失败
> 产物都在 test-instr/autotest/build/（已被 .gitignore 忽略）
> build/c_ops.asm / c_ops_ld.log / c_ops_words.hex / c_ops.vvp / c_ops.log

## `test-instr/autotest/run_csr.sh`

### 原第 2–16 行

> run_csr.sh -- CSR 指令（csrr / csrrw）功能回归入口
>
> bash test-instr/autotest/run_csr.sh
>
> 与 run.sh 同一套流程，换成 test_csr.asm + csr_tb.v：
> 1. 用仓库自带汇编器把 test_csr.asm 汇编成 hex
> 2. 用 iverilog 编译 csr_tb.v + rtl-design/*.v
> 3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
>
> 判据在 csr_tb.v：直接读寄存器堆本体 mem[组号*16+寄存器号]，
> 并比对 ctx_r 的实际跳转轨迹 —— 不看总线、不看控制字。
>
> 退出码：0 = CSR RESULT: PASS；1 = 编译错误/有失败/超时

## `test-instr/autotest/run_dma.sh`

### 原第 2–17 行

> run_dma.sh -- dma_ctrl（DMA 控制器原型）的组件级回归入口
>
> bash test-instr/autotest/run_dma.sh
>
> 编译并运行 dma_tb：
> * 被测：rtl-design/dma_ctrl.v
> * 真实从机：rtl-design/wide_ram.v + ram_win_adapter.v（内存，窗口语义）
> devices/gpio_reg.v（虚拟 GPIO 的真设备）
> * 不需要 CPU / 微码 / 汇编器，也不碰 soc_v2 / 北桥 / 内存图
>
> -D sim 是给 wide_ram 的：它在 initial 里清零，否则没写过的字读到 x。
> （dma_tb 自己也会清一遍，这里是双保险。）
>
> 退出码：0 = DMA RESULT: PASS；1 = 编译错误/有失败/超时

## `test-instr/autotest/run_dma_c.sh`

### 原第 2–32 行

> run_dma_c.sh -- 端到端（**C 版**）：用 C 写程序和 DMA 打交道，并跑通整条工具链
>
> bash test-instr/autotest/run_dma_c.sh
>
> 它验的是两件事：
> 1. DMA 能被程序用起来（和 run_dma_e2e.sh 同一个 tb、同一套 20 项判据）；
> 2. **C 工具链**（cproc → qbe → 汇编器）在新内存图下能用。
>
> 与 run_dma_e2e.sh 的关系
> dma_e2e.asm  : 手写汇编，把 r15 设成 0xAA 当结束标志
> dma_e2e.c    : C，设不了 r15，改往 0x0FFC 写一个 done magic
> dma_e2e_tb.v : 两种结束标志任一都认 —— 所以**同一个 tb、同一套判据**
> 同时覆盖两个版本，顺带证明两者语义一致。
>
> 工具链里踩过的三个坑（都在这里挡住）
> * `qbe` 的 myrisc32 后端把 crt0 的栈顶硬编码在
> `qbe-1.2/myrisc32/emit.c`。新内存图下必须是 `lui sp, 0x4`（sp = 0x4000）。
> **源码改了必须重编 qbe** —— 不重编的话栈落在 0x10000 的空洞里，
> 现象是"能跑但一用栈就错"。本脚本每次都 make 一遍 qbe。
> * `emit.c` 的 Ocopy 从栈槽取值的分支原来会 `goto Table`，而 omap 表里
> 没有 load 条目 → `die("no match for load(w)")`。**任何局部变量溢出到
> 栈槽的 C 函数都编不过**。已修（直接发 lw）。
> * 乘除单元在 `alu.v:62` 被 `ifdef USE_MULDIV` 整块裁掉（默认关）。所以
> **C 代码里不要出现乘法**：数组下标 `a[i]`（int*）要乘 4，而本测试全用
> 指针自增绕开。要真用乘法就给仿真加 -D USE_MULDIV。
>
> 退出码：0 = DMA_E2E RESULT: PASS；1 = 编译/汇编/仿真失败

## `test-instr/autotest/run_dma_e2e.sh`

### 原第 2–21 行

> run_dma_e2e.sh -- 端到端：跑整个 SoC，让 CPU 程序真的使用 DMA
>
> bash test-instr/autotest/run_dma_e2e.sh
>
> 做三件事：
> 1. 汇编 dma_e2e.asm（CPU 程序：填数据 → 故意违规 → 正常搬运 → 收回 → 比对）
> 2. 字节级 hex -> 字级 hex（宽 RAM 是字数组，$readmemh 要字级）
> 3. 编译 dma_e2e_tb.v + rtl-design/*.v 并运行
>
> 与另外两个 DMA 套件的分工：
> run_dma.sh    组件级（只例化 dma_ctrl + 自带小译码器）
> run_owner.sh  组件级（只例化北桥 + bus_ctrl_reg）
> 本脚本        **整机级**：CPU + 微码 + 北桥 + 所有设备都真的在跑
>
> 编译开关：-D test 是必须的（regf.v 的复位在 ifdef test 里，没有它寄存器堆
> 起不来）；-D sim 让宽 RAM 清零，读未写过的字不会拿到 x。
>
> 退出码：0 = DMA_E2E RESULT: PASS；1 = 编译错误 / 有失败 / 超时

## `test-instr/autotest/run_dma_vs_cpu.sh`

### 原第 2–17 行

> run_dma_vs_cpu.sh -- CPU 搬 RAM->GPIO 的拍数基线（DMA 的对照组）
>
> bash test-instr/autotest/run_dma_vs_cpu.sh
>
> 做三件事：
> 1. 汇编 dma_vs_cpu.asm（CPU 版拷贝循环）
> 2. 字节级 hex -> 字级 hex（宽 RAM 是字数组，$readmemh 要字级）
> 3. 编译 dma_vs_cpu_tb.v + rtl-design/*.v 并运行，量出拍/样本
>
> 配套：dma_tb.v + run_dma.sh 量的是 DMA 侧（6.00 拍/样本）。
> 本脚本量的是 CPU 侧（仿真基线 54.00 拍/样本）。
> 两者合起来就是 doc/dma-design.md §9.5 的那张表。
>
> 退出码：0 = DMA_VS_CPU RESULT: PASS；1 = 编译错误 / 有失败 / 超时

### 原第 28–32 行

> 汇编器的 bin/ 不进版本库，而且源码改动会改变它接受的语言：lexer.c 修好之后
> "-0x800" 这种负十六进制字面量才可用，而新内存图（doc/dma-design.md §3）的
> 程序全靠这种写法。这里无条件 make 一次 —— 已是最新时几乎零开销，改了源码
> 就自动重编。不这么做就会出现"改了 lexer.c 却拿旧二进制去汇编"，
> 失败信息完全指不到真正的原因。

## `test-instr/autotest/run_intr_cpu.sh`

### 原第 2–20 行

> run_intr_cpu.sh -- 【CPU 带中断测试】中断进入 + iret 返回一键入口
> （只测中断控制器本身的是 `make intr_ctrl_tb`，两者别混）
>
> bash test-instr/autotest/run_intr_cpu.sh
>
> 与 run_br.sh 同一套流程，换成 intr_cpu.asm + intr_cpu_tb.v：
> 1. 汇编 intr_cpu.asm
> 2. iverilog 编译 intr_cpu_tb.v + rtl-design/*.v（-D test -D USE_MULDIV）
> 3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
>
> 注意：这个 tb 会自己驱动 SoC 的 exti[4:0] 来制造中断，
> 所以 exti 是 tb 的 reg，不是悬空输入。
>
> 退出码：0 = 7 项检查全过；1 = 有失败/超时/编译错误
> 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
> build/intr_cpu.vcd   波形
> build/intr_cpu.log   运行日志

### 原第 31–35 行

> 汇编器的 bin/ 不进版本库，而且源码改动会改变它接受的语言：lexer.c 修好之后
> "-0x800" 这种负十六进制字面量才可用，而新内存图（doc/dma-design.md §3）的
> 程序全靠这种写法。这里无条件 make 一次 —— 已是最新时几乎零开销，改了源码
> 就自动重编。不这么做就会出现"改了 lexer.c 却拿旧二进制去汇编"，
> 失败信息完全指不到真正的原因。

## `test-instr/autotest/run_iret_branch.sh`

### 原第 2–21 行

> run_iret_branch.sh -- 【iret 返回地址：分支后立即被中断】一键入口
>
> bash test-instr/autotest/run_iret_branch.sh
>
> 与 run_intr_cpu.sh 同一套流程，换成 iret_branch.asm + iret_branch_tb.v：
> 1. 汇编 iret_branch.asm
> 2. iverilog 编译 iret_branch_tb.v + rtl-design/*.v（-D test -D USE_MULDIV）
> 3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
>
> 这条测试盯的是 cpu_2bus_ver.v 里 iret_addr 的**采样时机**：它与 pcptr 的
> data 在同一个 posedge 更新，所以恒定滞后 PC 一拍。当"跳转生效"的那一拍
> 紧跟着一个中断接受边界时，iret_addr 里留下的是跳转前的 fall-through。
> 修好后 iret_addr 应在中断接受那一拍捕获当时（已更新）的 PC。
>
> 退出码：0 = 4 项检查全过；1 = 有失败/超时/编译错误
> 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
> build/iret_branch.vcd   波形（含 pc_pointing / mc_mpc / iret_addr / isr_running）
> build/iret_branch.log   运行日志

### 原第 32–36 行

> 汇编器的 bin/ 不进版本库，而且源码改动会改变它接受的语言：lexer.c 修好之后
> "-0x800" 这种负十六进制字面量才可用，而新内存图（doc/dma-design.md §3）的
> 程序全靠这种写法。这里无条件 make 一次 —— 已是最新时几乎零开销，改了源码
> 就自动重编。不这么做就会出现"改了 lexer.c 却拿旧二进制去汇编"，
> 失败信息完全指不到真正的原因。

## `test-instr/autotest/run_jmp.sh`

### 原第 2–16 行

> run_jmp.sh -- jal / jalr 单独测试一键入口
>
> bash test-instr/autotest/run_jmp.sh
>
> 与 run_mem.sh 同一套流程，换成 jmp.asm + jmp_tb.v：
> 1. 汇编 jmp.asm
> 2. iverilog 编译 jmp_tb.v + rtl-design/*.v（-D test -D USE_MULDIV）
> 3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
>
> 退出码：0 = 10 项检查全过；1 = 有失败/超时/编译错误
> 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
> build/jmp.vcd   波形
> build/jmp.log   运行日志

### 原第 27–31 行

> 汇编器的 bin/ 不进版本库，而且源码改动会改变它接受的语言：lexer.c 修好之后
> "-0x800" 这种负十六进制字面量才可用，而新内存图（doc/dma-design.md §3）的
> 程序全靠这种写法。这里无条件 make 一次 —— 已是最新时几乎零开销，改了源码
> 就自动重编。不这么做就会出现"改了 lexer.c 却拿旧二进制去汇编"，
> 失败信息完全指不到真正的原因。

## `test-instr/autotest/run_led_flow.sh`

### 原第 2–21 行

> run_led_flow.sh -- 端到端：C 写的流水灯，从 cproc 一路跑到 GPIO 引脚
>
> bash test-instr/autotest/run_led_flow.sh
>
> 它验的是整条链：C 工具链（cproc → qbe → 汇编器）→ 微码 CPU → 北桥
> → gpio_reg.odr → led[3:0]，并**顺带把延时环的拍数标定出来**。
>
> 为什么要跑两遍（DLY_INNER = 200 / 400）
> 驻留 = DLY_OUTER * (A + DLY_INNER * C)
> A = 外层每趟的固定开销，C = 内层每迭代的拍数
> 单跑一遍只能拿到 (A + DLY_INNER*C)，两遍取**斜率**才能把 C 和 A 分开。
> 分开之后，"板上 27MHz 下一颗灯亮多久"才是算出来的：
> t = DLY_OUTER * (A + DLY_INNER * C) / 27e6
> 这正是 led_flow.s 头部那个"仿真实测 19.86 拍/次"的同一个做法 ——
> 微码取指公操作开销很大（约 10 拍/指令），按 IPC 粗估会差好几倍。
>
> 退出码：0 = LED_FLOW RESULT: PASS（两遍都过）；1 = 编译/汇编/仿真失败或有 FAIL

## `test-instr/autotest/run_link2.sh`

### 原第 2–16 行

> run_link2.sh -- 【跨目标文件链接】：C 和手写汇编分别汇编成两个 .mo，链在一起跑
>
> bash test-instr/autotest/run_link2.sh
>
> 它验的是工具链里一条**曾经完全不通**的路径。C 源码单文件那种用法一直是好的，
> 所以这条路径坏了很久没人碰到 —— 直到你想"内核用汇编写、任务用 C 写"。
>
> 踩的是什么
> qbe 的 myrisc32 后端给函数标签**不发 `.globl`**（myrisc32/emit.c 的
> myrisc32_emitfn()，原注释就写着 "no .globl"）。而链接器的可见性规则是
> "本 .o 的符号全可见，别人的**只认 global**"（ldcore.c 的 find_symbol）：
>
> static bool find_symbol(..., size_t self, ...) {

### 原第 18–43 行

> for (...) if (symtab_find_global(&objs[o]->syms, name, addr)) return true;
> }
>
> 于是"C 里定义、汇编里引用"的函数，在汇编那个 .o 看来是未定义符号。症状是
> 链接期一句 `错误：link2_asm.mo:N 未定义符号 'c_callback'`，指不到真正的原因。
>
> 对照：**数据**定义走 qbe 核心的通用 emitlnk()，那里一直有
> `if (l->export) fprintf(f, ".globl ...")`（qbe-1.2/emit.c:55）。函数这条
> 是自己手写的，把同样的判断补上就对了 —— 依据 `fn->lnk.export`，它由 cproc
> 的 `if (global) puts("export")`（cproc/qbe.c:1395）决定，所以 static 函数
> 仍然是 local，两个 .o 里同名的 static 不会被 check_duplicate_globals 拦下。
>
> 同一个毛病还有个小的：crt0 的 `_start` 也补了 `.globl`。因为 `ld -e` 查
> 入口用的是 find_symbol(..., self=0, ...)，即"**0 号 .o** 的全部符号 + 其它
> .o 的 global" —— 不标 global 的话，命令行里哪个 .mo 排第一会决定 -e 找不
> 找得到入口。
>
> 本测试盯什么
> **双向**都要跨 .mo，只测一个方向挡不住回退：
> main -> asm_helper      汇编定义、C 调用    -> link2_asm.s 手写 .globl
> asm_helper -> c_callback C 定义、汇编调用    -> 本次修复自动发的 .globl
> 把 myrisc32/emit.c 那三行改回去，本脚本在第 [5/6] 步就会红。
>
> 退出码：0 = LINK2 RESULT: PASS；1 = 编译/汇编/链接/仿真失败或有 FAIL

## `test-instr/autotest/run_mem.sh`

### 原第 2–16 行

> run_mem.sh -- lui / lw / lb / sw / sb 单独测试一键入口
>
> bash test-instr/autotest/run_mem.sh
>
> 与 run_muldiv.sh 同一套流程，换成 mem.asm + mem_tb.v：
> 1. 汇编 mem.asm
> 2. iverilog 编译 mem_tb.v + rtl-design/*.v（-D test -D USE_MULDIV）
> 3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
>
> 退出码：0 = 5 条全过；1 = 有失败/超时/编译错误
> 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
> build/mem.vcd   波形
> build/mem.log   运行日志

### 原第 27–31 行

> 汇编器的 bin/ 不进版本库，而且源码改动会改变它接受的语言：lexer.c 修好之后
> "-0x800" 这种负十六进制字面量才可用，而新内存图（doc/dma-design.md §3）的
> 程序全靠这种写法。这里无条件 make 一次 —— 已是最新时几乎零开销，改了源码
> 就自动重编。不这么做就会出现"改了 lexer.c 却拿旧二进制去汇编"，
> 失败信息完全指不到真正的原因。

## `test-instr/autotest/run_muldiv.sh`

### 原第 2–16 行

> run_muldiv.sh -- 乘除法单独测试一键入口
>
> bash test-instr/autotest/run_muldiv.sh
>
> 与 run.sh 同一套流程，只是换成 muldiv.asm + muldiv_tb.v：
> 1. 汇编 muldiv.asm
> 2. iverilog 编译 muldiv_tb.v + rtl-design/*.v（-D test -D USE_MULDIV）
> 3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
>
> 退出码：0 = 6 条乘除全过；1 = 有失败/编译错误
> 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
> build/muldiv.vcd   波形
> build/muldiv.log   运行日志

### 原第 27–31 行

> 汇编器的 bin/ 不进版本库，而且源码改动会改变它接受的语言：lexer.c 修好之后
> "-0x800" 这种负十六进制字面量才可用，而新内存图（doc/dma-design.md §3）的
> 程序全靠这种写法。这里无条件 make 一次 —— 已是最新时几乎零开销，改了源码
> 就自动重编。不这么做就会出现"改了 lexer.c 却拿旧二进制去汇编"，
> 失败信息完全指不到真正的原因。

## `test-instr/autotest/run_owner.sh`

### 原第 2–19 行

> run_owner.sh -- 北桥「所有权 + 违规通道」的组件级回归入口
>
> bash test-instr/autotest/run_owner.sh
>
> 编译并运行 owner_tb：
> * 被测：rtl-design/north_bridge_v2.v（2 主机口 + 11 设备端口 + owner mux）
> rtl-design/bus_ctrl_reg.v （OWN / PERR）
> * 真实设备：wide_ram + ram_win_adapter（d0 block0 / d1 data1，
> 有真实访问延迟 —— 锁存用例要靠它制造"事务在飞"的窗口）
> * 其余设备端口用 tb 内的 dev_stub 顶替（记录"有没有被碰过"）
> * **不需要 CPU / 微码 / 汇编器 / soc_v2**：tb 直接以两个总线主机的身份
> 驱动 h0 / h1，所以能精确指定"谁在什么时候访问哪个设备"
>
> -D sim 是给 wide_ram 的：它在 initial 里清零，否则没写过的字读到 x。
>
> 退出码：0 = OWNER RESULT: PASS；1 = 编译错误/有失败/超时

## `test-instr/autotest/run_pic.sh`

### 原第 2–31 行

> run_pic.sh -- 【C 工具链生成的是位置无关代码（PIC）】一键入口
>
> bash test-instr/autotest/run_pic.sh
>
> 不需要仿真、不需要板子 —— 这是**工具链属性**的测试，纯编译/链接：
>
> 1. cproc + qbe 把 pic_probe.c 编成汇编
> 2. 汇编里**不许有**绝对取址（`lla`，或展开后的 `lui rd, <符号>`）；
> 符号取址必须走 PC 相对：源码里通常写 `la`（汇编器展开成 auipc+addi），
> 也接受直接写 `auipc`。判据在**用 --pp 展开伪指令之后**的汇编上做，
> 否则 `la` 会被误判成"没有 auipc"（2026-11-08 修）。
> 3. 同一份 .mo 用 --text-base 0x4000 和 0x6000 各链一次
> 4. 两个镜像**逐字节相同**  <- 这就是 PIC 的定义
>
> 为什么判据是"两个基址的镜像逐字节相同"而不是"跑通了"：
> 跑通只能说明在**链接的那个基址**上算对了；绝对取址的代码换个加载地址
> 照样能编译、能链接，只是运行期悄悄指到老地方（而北桥对未译码地址是
> "静默成功"，所以症状往往不是崩，是数据不对）。逐字节比对是**直接**
> 验证"与基址无关"，不需要真去换个地址跑。
>
> 背景：`loadaddr()` 原来发的是 `lui rd, sym` + `addi rd, rd, sym`（绝对），
> 2026-10-06 先改成 auipc+addi；2026-10-18（c1183a0）起后端改发 **`la`**
> 伪指令（PIC），绝对版叫 `lla`（lui+addi）。所以本脚本先 `--pp` 展开再查。
> crt0 跳 main 也从 lui+addi+jalr 改成一条 PC 相对的 `jal zero, zero, @main`。
>
> 退出码：0 = 4 项检查全过；1 = 有失败
> 产物都在 test-instr/autotest/build/
> build/pic.asm / build/pic_pp.asm / pic_0x4000.bin / pic_0x6000.bin

### 原第 72–76 行

> 先把伪指令展开（这一步就是汇编器真正会做的事）：
> la  -> auipc @sym + addi @sym    （PC 相对，PIC）
> lla -> lui sym   + addi sym      （绝对，PIC 里不许有）
> ⚠ 2026-10-18（c1183a0）起 qbe 后端取符号地址改发 `la`，所以原始 asm 里
> 看不到 auipc；必须展开后再查，否则会把正确的 PIC 代码误判成失败。

## `test-instr/autotest/run_ramwin.sh`

### 原第 2–16 行

> run_ramwin.sh -- wide_ram + ram_win_adapter 的单独回归入口
>
> bash test-instr/autotest/run_ramwin.sh
>
> 编译并运行 ram_win_tb：
> * 被测：rtl-design/wide_ram.v + rtl-design/ram_win_adapter.v
> * 参考：legacy/handshake_bus_ram_64K.v（原字节串行实现，已移入 legacy）
> —— 同一组总线激励同时打给两边，读回窗口必须逐位相同
>
> 从仓库根运行：参考实现里的 virt_sram 会 $readmemh("/tmp/main.hex")，
> 虽然是相对/绝对路径无所谓，但保持和其它 autotest 一样的运行方式。
>
> 退出码：0 = RAMWIN RESULT: PASS；1 = 编译错误/有失败/超时

## `test-instr/autotest/run_repro.sh`

### 原第 2–17 行

> run_repro.sh -- 「循环被中断提前打断」的最小复现（仿真版）
>
> bash test-instr/autotest/run_repro.sh
>
> 它跑 threads/repro_sim.c（C 的 busy_wait + threads/kernel.s 的调度器），
> 结果不走串口，由 repro_tb.v 直接从 RAM 里读。
>
> 和上板那份 threads/repro.c 是同一个内核问题的两条腿：
> 上板量到「中断关着线性、中断一开就乱」，这个仿真给出**PC 轨迹**，
> 用来定位到底是哪一步把执行流带偏的。
>
> 产物：
> build/repro_sim.log      控制台输出（R[] / g_snap[] / 判定）
> build/repro_trace.log    PC 轨迹：cyc,pc,opcode,isr_running,mpc,g_tick

### 原第 26–39 行

> ⚠ 两个仿真参数是**有约束的**，2026-11 才把原因钉下来（见下），别随手改小：
>
> ① TICK_CYCLES 必须**明显大于**"中断进入 + ISR + iret"的总拍数。
> 定时器是 `TIMER_EN|TIMER_PERIODIC|TIMER_IE`、周期 = TICK_CYCLES 拍，
> 而 isr_trivial 本体实测 239 拍（15 条指令，一半是 lw/sw，每条 ≈12~15 拍）。
> 原来默认 200 < 239：**ISR 还没退出来、定时器又到期了** —— iret 那一刻
> 中断已经是 pending 的，于是前台每条指令都被打断一次（中断风暴）。
> 症状：所有阶段读数全是 0、`D nop` 也跑不完，看着像"程序根本没跑"。
> → 现在取 1200（≈5x 余量）。哪天 RTL 又变慢把 ISR 顶过 1200，同样的
> 症状会再来一次；调大这个值即可。
> ② NLOOP 决定总拍数，tb 的超时上限是 MAXC=700000（见 repro_tb.v）。
> 调度器 ISR 开着时每圈 ≈1.5k 拍（两个线程各分一半 + 每次 tick 的现场
> 存取），NLOOP=2000 要 3M+ 拍、必然超时（症状：D 过了、A/B/E 全 0）。
> → 现在取 300（总拍数 ≈445k），和 threads/README 里记录的实测对齐。

## `test-instr/autotest/run_sdram.sh`

### 原第 2–16 行

> run_sdram.sh -- SDRAM 设备（北桥设备 11/12）CPU 级端到端测试一键入口
>
> bash test-instr/autotest/run_mem.sh
>
> 与 run_muldiv.sh 同一套流程，换成 sdram.asm + sdram_tb.v：
> 1. 汇编 sdram.asm
> 2. iverilog 编译 sdram_tb.v + rtl-design/*.v（-D test -D USE_MULDIV）
> 3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径，必须在根目录跑）
>
> 退出码：0 = 全过；1 = 有失败/超时/编译错误
> 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
> build/sdram.vcd   波形
> build/sdram.log   运行日志

### 原第 27–31 行

> 汇编器的 bin/ 不进版本库，而且源码改动会改变它接受的语言：lexer.c 修好之后
> "-0x800" 这种负十六进制字面量才可用，而新内存图（doc/dma-design.md §3）的
> 程序全靠这种写法。这里无条件 make 一次 —— 已是最新时几乎零开销，改了源码
> 就自动重编。不这么做就会出现"改了 lexer.c 却拿旧二进制去汇编"，
> 失败信息完全指不到真正的原因。

## `test-instr/autotest/run_sdram_exec.sh`

### 原第 2–21 行

> run_sdram_exec.sh -- "程序住 block0" vs "程序住 SDRAM" 吞吐量对拍
>
> bash test-instr/autotest/run_sdram_exec.sh
>
> 做四件事：
> 1. 汇编 sdram_exec.asm（+ 跳板 sdram_exec_stub.asm）
> 2. **证明这份程序位置无关**：--text-base 0 与 --text-base 0x00800000 链接
> 出来的指令字节必须一模一样（hex 里的 `@地址` 指令行不算）——
> 不证这一条，"同一份二进制放两个地方"就只是口头假设。
> 3. 用 iverilog 编译 sdram_exec_tb.v + rtl-design/*.v + sdr_model.v
> 4. 同一个 vvp 跑两次：+case=bram / +case=sdram，抽出 METRIC 行做表
>
> 退出码：0 = 两个 case 都 PASS；1 = 有失败/超时/编译错误
> 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
>
> 开关：
> EXTRA_DEFS="-D ..."        透传额外 -D（sim_defs.sh 已默认加 -D BUS_PIPE，与板一致）
> BUS_PIPE_DEF=              去掉 -D BUS_PIPE，跑"不带总线片"的对照

## `test-instr/autotest/run_timer_cpu.sh`

### 原第 2–21 行

> run_timer_cpu.sh -- 【CPU 级定时器测试】MMIO 地址 + irq0/irq1 接线的端到端入口
>
> bash test-instr/autotest/run_timer_cpu.sh
>
> 与另外两套别混：
> * devices/timers/hsbus_timer-tb.v / hsbus_timer_pair-tb.v —— 定时器**语义**
> （`make timer_tb` / `make timer_pair_tb`），不跑 CPU、不碰北桥。
> * 本脚本 + timer_cpu_tb.v —— **接线**：定时器的 MMIO 地址、北桥 d10、
> irq0/irq1 -> intr_ctrl -> CPU 进入与 iret 返回。tb **不驱动 exti**
> （恒 0），所以中断只可能来自定时器。
>
> 流程（与 run_intr_cpu.sh 同一套）：
> 1. 汇编 timer_cpu.asm
> 2. iverilog 编译 timer_cpu_tb.v + 共用 RTL 清单（rtl_srcs.sh）
> 3. 从仓库根运行 vvp（微码 ./data/*.hex 是相对路径）
>
> 退出码：0 = TIMER_CPU RESULT: PASS；1 = 编译错误/有失败/超时
> 产物都在 test-instr/autotest/build/（根 .gitignore 已忽略）

## `test-instr/autotest/run_uart.sh`

### 原第 2–17 行

> run_uart.sh -- 新串口设备 uart_dev 的组件级测试
>
> bash test-instr/autotest/run_uart.sh
>
> 只编译串口那几个文件，**不碰 CPU / 微码 / 北桥 / soc**：
> * 被测：devices/std-uart/uart_dev.v
> * 串口本体：devices/std-uart/uart_rx_std_impl.v + uart_tx_std_impl.v
> （与硬件调试模块 DM 共用的同一份实现）
> * RX/TX FIFO：devices/fifo/fifo_ctrl.v + dual_port_mem.v
> （TX、RX 各一块，2048 字节存储 / 2047 可用）
>
> tb 用**环回**（tx 接回 rx）来验：写一个字节进总线 → 从串口绕一圈 → 读回来。
>
> 退出码：0 = UART RESULT: PASS；1 = 编译错误/有失败/超时

## `test-instr/autotest/run_uart_irq.sh`

### 原第 2–27 行

> run_uart_irq.sh -- 【UART TX 水位中断（复位值=排空）】端到端一键入口
>
> bash test-instr/autotest/run_uart_irq.sh
>
> 测的是横跨四个模块的一条链，而不是单个组件：
> 写 uart DATA -> TX FIFO 排空（TXWMK 复位值 = 2047 = 排空）
> -> uart_dev.irq_tx（电平）-> irq_map[5] -> intr_ctrl 挂 irqs[5]
> -> CPU 进 ISR @0x100 -> ISR 写 0x3F4 + W1C 清挂起 -> iret 返回 -> 不重入
> （程序把这一源配成上跳沿触发，否则电平在"FIFO 仍空"时会重入）
>
> 与 run_uart.sh 的分工：
> * run_uart.sh      = uart_dev 组件级（总线从机 + FIFO + 环回），**不含 SoC**；
> * run_uart_irq.sh  = 本文件，整颗 SoC + 微码 + intr_ctrl，只为一个事件通路上板
> 之前把那根线验穿。
>
> 与 run_intr_cpu.sh 的差别：
> * 那个 tb 用 exti[0]/[1] 手工注入中断、关注 iret 返回地址；
> * 这个 tb **不驱动 exti**：中断来自 UART 自己的 TX 水位，关注"水位电平→向量
> →ISR"，以及"配成上跳沿后 W1C 不重入"。
>
> 退出码：0 = 8 项全过；1 = 有失败/超时/编译错误
> 产物都在 test-instr/autotest/build/（已被根 .gitignore 忽略）
> build/uart_tx_irq.vcd   波形
> build/uart_tx_irq.log   运行日志

## `test-instr/autotest/run_use_csr.sh`

### 原第 2–28 行

> run_use_csr.sh -- 用寄存器组（CSR 0 = CTX）做上下文的抢占式多线程
>
> bash test-instr/autotest/run_use_csr.sh
>
> 它验的是整条链：cproc -> qbe -> 汇编器 -> ld 链 6 个目标文件 -> 微码 CPU
> -> 定时器中断 -> **swctx 切组** -> 用户串口 uart1_tx
>
> 和 run_blink2.sh 的关系
> blink2 验的是 handwr/ 那条路（线程管理器自己存 15 个寄存器，靠 LED 看节奏）。
> 这里验的是 threads/use_csr/ 那条路：ISR **一条寄存器都不存**，现场全靠
> 切寄存器组保住。出错的形态完全不同 —— 那边丢一个寄存器会表现为"周期乱"，
> 这边丢现场会表现为"字母不再交替"。
>
> 什么时候要带 USE_USART 和那几个 uart/fifo 源文件
> rtl_srcs.sh 那份清单**故意不含** devices/std-uart/ 和 devices/fifo/
> （只有 -D USE_USART / -D DBG 时才例化）。本程序**要用真串口**（这是它的
> 可见输出），所以这里自己把 5 个文件追加进去并打开宏 —— 反过来，
> run_blink2.sh 是关掉 TX（-DUART_NO_TX）跑的，别照抄错。
>
> 时间被压缩：板上时间片 1ms（27000 拍）、忙等 1<<18 圈；仿真里用 -D 改成
> 300 拍 / 几百圈，否则一个字符都发不完。**这份源码就是上板那一份**，只是多了 -D。
>
> 退出码：0 = USE_CSR RESULT: PASS；1 = 编译/汇编/链接/仿真失败或有 FAIL

### 原第 37–40 行

> 仿真参数：时间片压到 20000 拍、忙等几百圈（板上是 540000 拍 / 1<<18 圈）。
> ⚠ 时间片**不能**压到和一次切换同量级：切换里有一次 C 调用 + 4 次 MMIO，
> 实测约 380 拍。压到 300 拍时 CPU 几乎全在 ISR 里，线程一步都走不动
> （实测 400 万拍只各跑 2 轮）。20000 拍下内核占比约 2%。

## `test-instr/autotest/sdram.asm`

### 原第 1–28 行

> sdram.asm -- SDRAM 设备（经北桥的设备 11/12）CPU 级端到端测试
>
> 为什么要这条：设备本身已在 devices/sdram/ 里单独测过（正例 + 6 负例），
> 但"接进 SoC"要验的是**另外三件事**：
> 1) 北桥译码：0x0080_0000 必须落到设备 11（8 处拼接里漏一处就会错位）
> 2) 窗口语义端到端：CPU 的非对齐 lw/sw/lbu/sb 由设备侧保证（cpu_2bus_ver.v
> 只按 req_byte_en 掩码、不做移位，移位必须在设备里做）
> 3) 配置口（设备 12，0xFFFF_E800）能读，且 RAM/MMIO 没被踩
>
> 本程序**不自己算期望值** —— 它只负责"写已知值、把读到的原样存进 RAM"，
> 期望值由 sdram_tb.v 从**颗粒模型内部阵列**（独立裁判）算出来比对。
> 自己算期望值等于拿被测对象当裁判（device 那套测试里踩过这个坑）。
>
> 只用 addi/lw/lbu/sw/sb/lui/nop（不碰分支/jal，与其它 autotest 一致）。
> 结束标志：r15 = 0xAA（marker），tb 见到再采样。
>
> 结果存放（tb 按这张表读 RAM）：
> 0x100..0x10C  对齐读回的 4 个字
> 0x110/0x114   非对齐 lw（off=1 / off=2）读回的原值
> 0x118         非对齐 lbu（off=1）读回的原值
> 0x11C         非对齐 sb 后 lbu 读回的原值
> 0x120         非对齐 sb 所在那个字的整字读回
> 0x124         SDRAM 配置口 +0x00 = REF_PERIOD
> 0x128         SDRAM 配置口 +0x08 = STATUS
> 0x12C         RAM（0x200）往返值
> 0x130         GPIO ODR（0xFFFF_F800）往返值

## `test-instr/autotest/sdram_exec.asm`

### 原第 1–49 行

> sdram_exec.asm —— "程序直接放在 SDRAM 里执行" 的吞吐量测量
>
> 回答的问题
> 把取指从 block0（片内 RAM，快路径）换成 SDRAM 窗口（握手总线 + 控制器）之后：
> * 每条指令多花几拍？        -> [1] 纯 ALU 循环（无数据访问，只剩取指）
> * 连续写一个字要几拍？      -> [2] 写循环（取指 + sw）
> * 连续读一个字要几拍？      -> [3] 读循环（取指 + lw）
> 三段的**代码一模一样**，只有放置位置不同（run_sdram_exec.sh 跑两次）。
>
> 怎么测（为什么用定时器而不是数 tb 的拍）
> 用自由运行定时器（0xFFFF_EC00 通道 0，SRC_EXT=0 即每 clk 减 1）夹住循环：
> t0 = COUNT;  循环;  t1 = COUNT      -> 拍数 = t0 - t1
> 它测的是**墙上时间**，所以总线等待（SDRAM 上电 200us、刷新占用）都算进去 ——
> 这正是"吞吐量"要的那个数。这个定时器在板上已经拿 REF_PERIOD 校准过
> （实测 385.8 拍 / 配置 384），这里只把它当拍数计用，不碰中断和 STATUS。
>
> ⚠ 系统性偏差：t1 是在"读 COUNT 那条 lw"的过程中被采样的，窗口里恒多算
> 一条指令左右。14000 条指令的循环上这点偏差 < 0.01%，写进结论时忽略。
>
> 位置无关：同一份二进制放两个地方
> * 控制流只用 PC 相对（bneq @label）；
> * 数据访问只用"寄存器基址 + 立即数"（r0 / r9 / r10 三个基址），
> 没有任何标签的绝对地址。
> 所以 --text-base 0 与 --text-base 0x00800000 出来的字节**应当完全一样**，
> run_sdram_exec.sh 里 cmp 一次，把"应当"变成"确实"（不一样就说明这段代码
> 偷偷依赖了绝对地址，测量也就没意义了）。
>
> 寄存器（只有 r0-r15 十六个，AW=4）
> r0=0  r9=定时器基址  r13=循环计数  r10=SDRAM 窗口指针
> r6=字数  r7=写值  r11=读回的字  r8=t0/t1 暂存（落盘后立刻腾出来）
> r1-r7, r10-r12, r14, r15 = 12 个互相独立的 ALU 累加器（r8/r9/r13 不参与，留给基址与计数）
> ⚠ 没有"marker 寄存器"这回事：r15 就是第 12 个累加器，它一拍拍路过 0xAA。
> 完成信号走内存（0x2030 写 0xDEADBEEF），见 [5]。
>
> 结果块（写进 block0 的 **0x2000** 起，tb 读 RAM 打印）
> ⚠ 不用 0x100：bram 版里程序自己从 0x0 铺开（镜像 ~0x260），而 t0 是**在
> 循环之前**就落盘的 —— 放 0x100 会把自己后面的代码擦掉。
> 0x2000 ALU t0    0x2004 ALU t1    0x2008 ALU 指令数(14000)
> 0x200C WR  t0    0x2010 WR  t1    0x2014 WR  字数(256)
> 0x2018 RD  t0    0x201C RD  t1    0x2020 RD  字数(256)
> 0x2024 写完读回最后一个字（期望 0x00001234）
> 0x2028 读循环最后读到的字（期望 0x00001234）
> 0x202C SDRAM 配置口 STATUS（init_done 必须为 1，证明 SDRAM 真的活着）
> 0x2030 done 哨兵 0xDEADBEEF（tb 见到它才收工；最后一个 store）

### 原第 55–58 行

> [0] 起跑定时器：LOAD/COUNT = 0xFFFFFFFF，CTRL 的 EN 拉起来
> （LOAD 在 EN 0->1 且 COUNT==0 时才自动装载；这里 COUNT 非 0，直接倒数）

### 原第 66–70 行

> [1] 纯 ALU 循环：12 条互不依赖的 addi + 计数 + 分支 = **14 条/轮**
> 1000 轮 = 14000 条指令。没有一条数据访问，所以窗口里只有"取指"。
> 12 个累加器互不依赖，避免任何 RAW 相关的额外等待把 CPI 测歪。

### 原第 92–96 行

> [2] 写循环：向 SDRAM 窗口 0x0080_1000 起连续写 256 个字
> 4 条/字（sw / 指针+4 / 字数-1 / 分支）。窗口 +0x1000 是为了**避开代码**：
> SDRAM 版里程序自己就住在 0x0080_0000，写到那里等于把自己擦掉。

### 原第 114–118 行

> [3] 读循环：把刚写的 256 个字读回来（同一片地址 -> 期望值已知，不含 X）
> 4 条/字。lw 的结果**不喂给下一条指令**，这样窗口里就纯粹是
> "取指 + 读事务"，不会掺进数据相关的等待。

### 原第 142–147 行

> [5] done 标志：**不能用寄存器当 marker**
> r15 在 ALU 循环里是 12 个累加器之一，会一拍拍路过 0xAA（=170）—— tb 要是
> 盯 r15，就会在第 170 轮上以为程序跑完了（这个坑当场踩过一次：结果块全 0，
> 总拍数只有 2 万）。改成往内存里写一个哨兵，tb 盯内存。

## `test-instr/autotest/sdram_exec_stub.asm`

### 原第 1–16 行

> sdram_exec_stub.asm —— 把取指"搬"到 SDRAM 的两条指令跳板
>
> 为什么需要它
> 复位向量是硬连线到 0 的（rtl-design/pcptr.v:35 的 `data <= 0`），所以 CPU 第一
> 条指令**只能**从 block0 的 0x0 取。要测"程序住在 SDRAM 里执行"，就必须先在
> block0 放一个跳板，再让 SDRAM 那边接着跑。
>
> 这也正是真实 bootloader 第二阶段要做的事（把镜像搬进 SDRAM 再跳过去），
> 所以这两条指令不是测试用的权宜之计，是那条路本身。
>
> 0x0080_0000 用 `lui r1, 0x0800` 造（lui 左移 12 位）；`jalr` 的基址是**寄存器**，
> 所以这里必须是 lui+jalr，不能用 `jal`（jal 的 @label 回填的是 PC 相对偏移，
> 拿它当绝对地址用会跳到 "target - 本条地址" 去 —— uart1_test.s:73 记过这个坑）。

## `test-instr/autotest/sdram_exec_tb.v`

### 原第 1–32 行

> sdram_exec_tb.v -- "程序住在 block0" vs "程序住在 SDRAM" 的吞吐量对拍
>
> 用法：bash run_sdram_exec.sh（汇编 + 编译 + 跑两种放置 + 出表）。别单独跑 vvp。
>
> 测的是什么
> 同一份二进制（sdram_exec.asm，位置无关）放两个地方各跑一遍：
> case=bram   : 镜像铺在 block0（0x0 起，片内 RAM），数据还是访问 SDRAM 窗口
> case=sdram  : block0 只放两条指令的跳板（sdram_exec_stub.asm），镜像放进
> **颗粒模型的阵列**里（= 0x0080_0000 起），取指从此走
> 北桥设备 11 → 窗口层 → 字级层 → 控制器 → 颗粒
> 拍数由程序里的自由运行定时器给出（见 sdram_exec.asm 头部说明）。
>
> 期望值不来自被测对象
> * 结果块里的 t0/t1 只是"定时器读数"，吞吐量由 tb 除出来；
> * 完成信号是内存里的 0xDEADBEEF 哨兵（0x2030），不是寄存器值；
> * 颗粒阵列里 code 区（前 256 字）在跑完后要和镜像**逐字相同** ——
> 证明 SDRAM 版没有把自己的代码踩掉（写循环刻意从 +0x1000 起）；
> * 数据区（0x1000 起的 256 字）直接查颗粒阵列，必须全是 0x1234。
>
> 时钟
> 27.0MHz（37.04ns），与真实板一致：颗粒模型的上电 200us 是**按真实时间**判的，
> 控制器的上电计数是**按拍数**算的，只有在这个频率下两者才对得上。
>
> 输出
> "METRIC <case> <name> <value>"  每行一个指标（run_sdram_exec.sh 抽出来做表）
> "EXEC RESULT: PASS/FAIL"

## `test-instr/autotest/sdram_tb.v`

### 原第 1–29 行

> sdram_tb.v -- SDRAM 设备接进 SoC 之后的 CPU 级端到端测试（配合 sdram.asm）
>
> 用法：用同目录 run_sdram.sh（汇编 + 编译 + 从仓库根运行），别单独跑 vvp。
>
> 被测链路（这条才是"接进 SoC"要验的，不是设备自己那份测试能覆盖的）：
> CPU → bus_reg_slice?（本 tb 不带）→ 北桥设备 11/12 → sdram_dev → sdram_32b → 颗粒
>
> 独立裁判
> 期望值**不来自被测设备**，而是：
> * 写在窗口里的字节 → 直接查**颗粒模型内部阵列**（sdrb），逐字节核对；
> * 非对齐读的窗口值 → 从颗粒阵列取 A/B 两个字按窗口定义自己拼：
> window = (A >> 8*off) | (B << (32-8*off))
> 程序（sdram.asm）只负责"写已知值、把读到的原样存回 RAM"，它不算期望值。
>
> 时钟
> 用 27MHz（37.04ns），与真实板一致 —— 控制器内部那 200us 上电计数是按拍数算的，
> 而颗粒模型的 T_POWERUP_NS 是**按真实时间**判的，两者只有在这个频率下才对得上。
> 其它 autotest 用 #5（10ns）是为了跑得快，这里不能用（模型会报"上电 200us 未到就 MRS"）。
>
> 输出
> 每条:  "  PASS/FAIL <name> <tag> ..."
> 汇总:  "SDRAM SUMMARY: <pass>/<n> PASS, <fail> FAIL"
> 结论:  "SDRAM RESULT: PASS" / "SDRAM RESULT: FAIL (...)"
> run_sdram.sh 以退出码 0/1 反映结论。

### 原第 213–218 行

> ⚠ STATUS 是**活寄存器**：自动刷新可能正好在这一次读的中间
> （state=REFRESH / busy=1 / refresh_active=1）—— 那是**正常行为**，
> 所以查的是不变量而不是某个固定值：
> * init_done 必须为 1（走到这里初始化早过了）
> * refresh_active=1 ⇒ state=REFRESH(5) 且 busy=1
> * refresh_active=0 ⇒ state=IDLE(2)    且 busy=0

## `test-instr/autotest/sim_defs.sh`

### 原第 2–38 行

> sim_defs.sh -- CPU 级 autotest 共用的**仿真期宏默认值**（唯一一份真相）
>
> 为什么要有这个文件
> 板级默认配置在 tops/dbg/Makefile 里：`make full`
> = -D DBG + 乘除法 + 用户 UART + **总线寄存器片（-D BUS_PIPE）**
> 而 CPU 级 runner 各自有一串宏 `EXTRA_DEFS`。两者会漂 —— 一旦漂了，就会出现
> 最坏的一种情况：**烧到板子上的那个配置没人测**。
>
> 这不是假想的：2026-10-09 那个"总线寄存器片每个事务白烧 2 拍"的时序 bug，
> 就**只有**在 -D BUS_PIPE 下才测得出来（不带它时那两级状态机与那两个
> FF 根本不在网表里，单测全绿）。当时靠人肉加 EXTRA_DEFS 才发现。
>
> 所以这里把**板级关心的那个开关**也设成仿真默认，思路与 rtl_srcs.sh 一致：
> 只在一份地方定义，各 runner source 一次，别把 `-D BUS_PIPE` 抄 19 遍。
>
> 谁 source 它
> * rtl_srcs.sh 顶部会 source 一次（因此 16 个用共用清单的 runner 自动拿到）；
> * 另外 3 个自带源清单的（run_dma / run_owner / run_ramwin）各自 source 一次。
> run_pic（只验编译器，不编 RTL）与 run_uart（只编串口设备，不含 soc_v2）
> 不 source —— 那个宏对它们没有意义。
>
> 用法（runner 里，$DIR 必须先算好）
> . "$DIR/sim_defs.sh"        # 定义/补全 EXTRA_DEFS
> iverilog ... ${EXTRA_DEFS:-} ...
>
> 关掉总线寄存器片（跑"不带片"的对照）：
> BUS_PIPE_DEF= bash test-instr/autotest/run_owner.sh
> 整体覆盖（自己的开关会**追加**在默认后面）：
> EXTRA_DEFS="-D FOO" bash test-instr/autotest/run_owner.sh
>
> ⚠ 重复 source 是安全的（幂等保护）——run_blink2/run_timer_cpu 会 source
> rtl_srcs.sh 两次。

## `test-instr/autotest/tb.v`

### 原第 1–26 行

> tb.v -- I/R 型指令微码回归测试台（配合 test_ir.asm）
>
> 用法：不要单独跑 vvp，用同目录的 run.sh（它会汇编 + 编译 + 从仓库根运行）。
> 原因：mcode_ctrl_v2.v 用相对路径 ./data/mcode_init.hex 载入微码，
> vvp 必须从仓库根执行；run.sh 已经处理。
>
> 波形：导出到 +vcd= 指定的路径（run.sh 传 build/autotest.vcd）。
> 只导关键信号（PC / 微码控制器 / IR / 译码 / ALU / 寄存器写口 / 总线），
> 故意不导 64KB SRAM 和微码 BRAM，否则 VCD 会非常大。
>
> 工作方式（**不使用 sw/lw/分支**，避免未修改的指令干扰）：
> 1. 上电前把 test_ir.asm 的 hex 预装进 SoC 的 virt_sram（先整块清零）。
> 2. 释放复位，读**寄存器堆**：
> r15 == 0xAA（marker A）时抓 r3..r14（12 条结果）
> r15 == 0xBB（marker B）时抓 r3..r9 （7 条结果）
> 3. 与 expected[] 比对。
>
> 输出：
> 每条:  "  PASS  <name>  r<N> got=0x... [exp=0x...]"
> 汇总:  "AUTOTEST SUMMARY: <pass>/19 PASS, <fail> FAIL"
> 结论:  "AUTOTEST RESULT: PASS" 或 "AUTOTEST RESULT: FAIL (...)"
> IPC :  "=== IPC 统计 ..." 表（每指令类型的 CPI / IPC）
> 加 +ipc_trace 逐条打印；run.sh 可透传：bash run.sh +ipc_trace
> run.sh 以退出码 0/1 反映结论。

### 原第 51–68 行

> IPC 统计（每指令类型）
> 边界判据**不能**用 tbs/cputb.v:10 的 req_ready && step==0 && opcode!=0：
> 等 ALU 的指令（mul/div）第一字就是 mc_wait_alu_done，mpc 原地保持，
> 于是 step 恒为 0，那个判据会在整个等待期每拍触发一次。
> 这里改用 get_instr_opcode —— 取指公操作最后一行(mpc==1)打出的寄存器
> （2026-11 取指预取后 IF 就是 2 个字，见 mcode_srcs/00-0-ifetch-public-operate-nop）
> 脉冲，每取一条指令恰好一次。
> 注意边界那拍 pc.pointing 已经指向下一条（取指时就 +4 了），
> 所以本条的地址 = pc.pointing - 4。
> 相邻两次边界的拍数差 = 前一条指令的实际吞吐代价（含它自己的取指），
> 指令名直接从边界的 id.instruct 解出，不依赖 asm 的行序；
> 想加/换被测指令只管改 test_ir.asm，这里不用跟着改。
>
> 注意：lw/sw 现在也是固定拍数（宽 RAM 一次访问 2~3 拍），但它会随对齐/
> 访存宽度变化，本表仍不含；test_ir.asm 也刻意不使用访存/分支指令。
> nop 是伪指令（编码为 addi r0,r0,0），单列一档，不混进 addi。

## `test-instr/autotest/test_csr.asm`

### 原第 1–15 行

> test_csr.asm -- CSR 指令（csrr / csrrw）功能自查程序
>
> 被测：
> csrr  rd, rs2, offset          rd = csr[R[rs2] + sext12(offset)]
> csrrw rd, rs1, rs2, offset     rd = csr[a];  csr[a] = R[rs1]   (a = R[rs2]+off)
>
> 目前只实现了 CSR 0 = CTX（寄存器组号，5 位）。它的作用是把 regf 的 BSRAM
> 地址高位切走（见 regf.v 顶部「上下文维度」），所以这一套测试同时也是
> 「上下文真的切开了」的验收。
>
> 结果全部留在寄存器堆里，由 csr_tb.v 直接读
> soc.cu.rf.u_ram.mem[组号*16 + 寄存器号]
> 逐项比对，并比对 ctx_r 的跳转轨迹 —— 不看总线、不看控制字。

### 原第 39–42 行

> ── 原子交换：csrrw rd, rd, r0, 0，rd = r7 = 3 ─────────────────────
> 读回值写进 {旧组, r7}（BSRAM 在沿上采到的是沿前的地址），
> 而新 ctx 取的是**旧组**的 R[r7]。所以组 1 的 r7 拿到旧 ctx=1，
> ctx 拿到 3。一条指令完成"存旧号 + 装新号"。

## `test-instr/autotest/test_ir.asm`

### 原第 1–23 行

> test_ir.asm -- I 型 / R 型指令功能自查程序（不含任何内存/分支指令）
>
> 背景：sw / lw / beq 等指令的微码这次**没有改**，它们和新的取指公操作交互会
> 干扰结果（实测 sw 之后的乘除法会读到 0）。所以本测试只用
> addi（算已改过）+ 19 条被测 I/R 指令，结果全部留在寄存器里，
> 由 tb 直接读寄存器堆。
>
> 寄存器不够放 19 个结果（只有 r1..r15），所以分两批，用 r15 当 marker：
> Phase A: 12 条 -> r3..r14, 然后 r15 = 0xAA
> Phase B:  7 条 -> r3..r9,  然后 r15 = 0xBB
> tb 见到 0xAA 抓第一批、见到 0xBB 抓第二批（此时第一批已被覆盖前就读走了）。
>
> 输入: r1 = 10, r2 = 3
> 序号 -> 指令 -> 寄存器 -> 期望值（见 tb.v）：
> 0  shli r3=40   1 srai r4=2    2 subi r5=6    3 muliu r6=30
> 4  diviu r7=3   5 remiu r8=1   6 add r9=13    7 cmp r10=1
> 8  and r11=2    9 or  r12=11  10 shl r13=80  11 sra r14=1
> 12  sub r3=7    13 xor r4=9    14 cmpu r5=0xFFFFFFFF
> 15  mulu r6=30  16 divu r7=3   17 remu r8=1   18 not r9=0xFFFFFFF5
> 注：roli/rol 两条已于 2026-10-18 随 ALU 的 GROL 码一起删除，槽位换成
> 新增的 srai/sra（算术右移），保证这里仍是 19 条 I/R 覆盖。

## `test-instr/autotest/timer_cpu.asm`

### 原第 1–35 行

> timer_cpu.asm -- 【CPU 级定时器测试的程序】配合 timer_cpu_tb.v
>
> 测的是**接线**，不是定时器本身（定时器自己的语义由 devices/timers/ 的
> 两个组件 tb 钉死，24 + 12 项）。这里要证明的是这条链子整条通：
>
> 定时器通道 0/1（0xFFFF_EC00 / +0x10）
> -> 北桥设备端口 d10（MMIO 槽 27）
> -> irq0 / irq1（2026-11 起一位一个源：T0=0、T1=1，不再与 exti 线或）
> -> intr_ctrl 的中断 0/1
> -> CPU 真的进去、iret 真的回来
>
> 判据全靠"两个通道各自的 ISR 有没有跑、跑完有没有正确返回"：
> ISR0（irq0，定时器通道 0）置 r14 = 0xCC，证据字 mem[0x300] = 0xAA
> ISR1（irq1，定时器通道 1）置 r13 = 0xBB，证据字 mem[0x304] = 0xBB
> 两个都等到 -> 主程序置 r15 = 0x5A（tb 拿它当"全流程跑完"的 marker）
>
> ⚠ 本 tb **不驱动 exti**（exti 恒 0），所以这里的中断只可能来自定时器 ——
> 这正是"irq0/irq1 接上了"和"exti 那条老路没被顶掉"的分界线。
>
> 寄存器分工（ISR 只用 r8/r11，再加自己的证据寄存器，不碰主程序的 r9/r15）：
> r9  = 0xFFFF_EC00  定时器基址（通道 0；通道 1 = +0x10）
> r11 = 同一个基址（ISR 里临时用）
> r13 = 0xBB  ISR1 的证据；r14 = 0xCC  ISR0 的证据
> r15 = 0x5A  主程序末尾的 marker
>
> 数据地址：
> 0x300  ISR0 证据字；0x304  ISR1 证据字
> 0x308  计数器阶段读回的 COUNT（tb 拿去比对）
> 0x3F0 / 0x3F4  计数阶段的握手字（tb 发 gpio[0] 脉冲用）
>
> ⚠ 计数器阶段用的是 gpio[0]（引脚 79，流水灯板上还接着 WS2812 的 DIN）：
> 本程序把它写成"释放"，靠内部弱上拉维持高 —— 谁再拿它当输出驱波形，
> 计数器就会把自己驱的边沿数进去。

### 原第 51–56 行

> ── 1) 配置两个定时器通道 ───────────────────────────────────────────────
> 基址 0xFFFF_EC00（= -0x1400）：+0x00 CTRL0 +0x04 LOAD0 +0x08 COUNT0
> +0x0C STATUS0
> +0x10 CTRL1 +0x14 LOAD1 +0x18 COUNT1
> +0x1C STATUS1
> 两个通道都走"单次 + 允许中断"：EN=1, MODE=0, IE=1 -> CTRL = 0b00101

### 原第 78–83 行

> ── 3) 计数器阶段：把 gpio[0] 当计数输入 ─────────────────────────────────
> soc_v2.v 里接的是 `cnt_in0 <- ~idr[0]`（取**引脚真实电平**再反相），
> 板上这根脚是弱上拉的，所以：空闲 = 高 -> 反相后 = 0。
> 顺序**必须**是"先释放引脚、再使能计数器"：
> 写 ODR[0]=1 会把输出级释放（引脚被弱上拉拉高），那一刻 ~idr[0] 是
> 一个 1->0 的下降沿；如果计数器已经使能了，这一下会被多算一个数。

### 原第 111–119 行

> ISR0 @0x280（irq0 = 定时器通道 0）
> 两处 ack 都要做，顺序不能反（与 intr_cpu.asm 的 ISR 同一个道理）：
> 1) 先清**定时器**的到期标志（W1C）——irq0 是电平，线不撤下去，
> 下面那步清完 intr_ctrl 的挂起位下一拍又会被置回来；
> 2) 再清 **intr_ctrl** 的挂起位（写 0x0c = 1 清 bit0）——intr_ctrl 是
> "触发脉冲 + 粘滞标志"两段式，不清它，iret 之后立刻重入同一个中断。
> 单次模式到期后会自己停下（EN 自动清零），所以不需要再关 EN。

## `test-instr/autotest/timer_cpu_tb.v`

### 原第 1–46 行

> timer_cpu_tb.v -- 【CPU 级定时器测试】走完整 SoC + 微码，验证定时器的接线
> （配合 timer_cpu.asm；用法见同目录 run_timer_cpu.sh）
>
> 和 devices/timers/ 那两个组件 tb 的分工：
> * hsbus_timer-tb.v / hsbus_timer_pair-tb.v：钉死**定时器自己的语义**
> （周期、单次、W1C、计数器模式……），不跑 CPU、不碰北桥。
> * 本 tb：钉死**接线**。定时器的语义在这里一律用最简单的"单次+IE"，
> 要证明的是这条链子整条通：
> 通道 0/1 的 MMIO（0xFFFF_EC00 / +0x10）
> -> 北桥 d10（MMIO 槽 27）
> -> irq0/irq1
> -> intr_ctrl 的中断 0/1
> -> CPU 进入 + iret 返回
>
> ⚠ 本 tb **不驱动 exti**（恒 0），所以中断只可能来自定时器。这条很重要：
> irq0/irq1 在 soc_v2.v 里是 `exti[0]|timer_irq0` 那样**或**上去的，
> 不驱动 exti 还能收到中断，才说明定时器那一侧真的接上了。
>
> 判据（12 项）
> ── 中断阶段：两个通道的 MMIO 与 irq 接线 ──
> 1 reg-load0   ch0 LOAD 读回 20：说明 0xFFFF_EC04 落到了 ch0
> 2 reg-load1   ch1 LOAD 读回 120：说明 0xFFFF_EC14 落到了 ch1（通道选择位对）
> 3 ch0-isr     mem[0x300] == 0xAA：通道 0 的中断进到了 CPU
> 4 ch1-isr     mem[0x304] == 0xBB：通道 1 的中断进到了 CPU
> 5 irq0-line   nb_irq_lines[0] 曾经拉高过（定时器 -> 机器的 irq0）
> 6 irq1-line   nb_irq_lines[1] 曾经拉高过（定时器 -> 机器的 irq1）
> 7 ch0-onestop 单次到期后 EN 自动清零、且 ISR 的 W1C 生效（flag=0）
> 8 done        r15 == 0x5A：两个中断都进入并 iret 成功
> ── 计数阶段：gpio[0] -> IDR -> 反相 -> 定时器（只有整机级能测到它）──
> 9 cnt-src     通道 0 的 CTRL.SRC==1：确实被切成了计数器模式
> 10 cnt-hold    **按住不放期间计数不增加**：证明 EDGE=1 数的是"松开"那一下
> 11 cnt-final   松开那一刻计入第 6 个：数的边沿确实落在"释放"上
> 12 cnt-prog    程序自己读回的 COUNT 与 tb 的观测一致（0xFFFFFFF9）
>
> tb 对 gpio 的建模（关键）：这里那个 `pullup` 代表**板外**必须提供的高电平
> （两份 .cst 都刻意不使能内部上拉 —— 理由见那里的注释；要用计数器就得自己
> 上拉）。不给它，软件把 ODR 写 1 释放引脚之后引脚悬空、IDR 读到 z，
> 计数器既数不清也没法判断极性。外部事件 = "拉低 8 拍 + 释放 8 拍"。
>
> 输出：
> 每条: "  PASS/FAIL  <name>  <说明>"
> 汇总: "TIMER_CPU SUMMARY: <pass>/12 PASS, <fail> FAIL"
> 结论: "TIMER_CPU RESULT: PASS" / "TIMER_CPU RESULT: FAIL (...)"
> run_timer_cpu.sh 以退出码 0/1 反映结论。

### 原第 73–77 行

> gpio 的板级模型
> "板外上拉"（代表外部上拉电阻）+ 一个"外部驱动"：drv_lo=1 时把 gpio[0]
> 强拉低（= 事件按下），否则放手（z）让上拉把它拉回高（= 空闲）。
> gpio_reg 自己那个三态门
> （ODR=0 时强拉低）也挂在同一根线上，正好一起验证"先释放再使能"的顺序。

### 原第 134–138 行

> 阶段 1 的"单次自动停 + W1C"证据，必须**当场 latch**
> 因为阶段 2 会把通道 0 重新使能成计数器（EN 又变 1），到测试末尾再去读
> 就看不到阶段 1 的状态了。所以在跑的时候就盯住：
> seen_onestop     : 还处于定时器模式(SRC=0) 且 flag=1 且 EN 已被硬件自动清 0
> seen_flag_clear  : 之后（同一个模式里）flag 又变回 0 = ISR 的写 1 清生效

### 原第 229–236 行

> ═══ 阶段 B：外部事件 —— gpio[0] 上发 NPULSE 个"拉低+释放" ═══
> 极性判据全在这里：
> * 每发一个**完整**事件，计数器应当 **+1**（无论 EDGE 配哪条沿）；
> * 然后**按住不放**再观察：本用例配的是 EDGE=1（数 ~idr 的下跳沿，
> 也就是引脚的"松开"），所以按住期间计数必须**不动**；
> * 松开那一刻才 +1。
> 这三步合起来才能把"反相 + 数哪条沿"钉死 —— 只数完整脉冲的话，
> EDGE=0 和 EDGE=1 的结果是一样的，测了等于没测。

## `test-instr/autotest/uart_dev_tb.v`

### 原第 1–38 行

> uart_dev_tb.v -- uart_dev（新串口设备）的组件级测试
>
> bash test-instr/autotest/run_uart.sh
>
> 怎么测
> **把 tx 接回 rx（环回）**，然后用总线当主机：写一个字节进去，等它从串口上
> 绕一圈回来，再从 DATA 读出来。这一条同时压到了：
> TX 帧格式 → tx 引脚 → rx 引脚 → RX 采样/移位 → RX FIFO → 总线读
> 比"分别看 tx 波形、单独测 RX"更能说明问题，也不用在 tb 里写一个串口解码器。
>
> 波特率取小值（DIV=1，位周期 2 拍）让仿真快；DIV 的**值**本身另有专门用例。
> ⚠ 不要图快用 DIV=0：uart_rx_std_impl 的 rx 有两级同步触发器，那 1 拍相位
> 偏差正好等于一个位周期，采样点压在跳变沿上，只有约一半的帧能收对。
> 这是器件的固有限制（真实链路 DIV 要远大于 2），不是设备 bug。
>
> 覆盖
> TC1 复位：DIV 读回 116；STAT 的 tx_ready=1、rx_req=0、rx_empty=1
> TC2 DIV 读写回环（1 / 233）
> TC3 单字节环回：写 0xA5，等到 rx_req，读回来还是 0xA5
> （同时也验 TX FIFO 空->非空后的**第一个字节**没发成旧值）
> TC4 多字节顺序：连写 4 个不同字节（**不轮询 tx_ready**），读回顺序一致
> TC5 「一次读 = 恰好弹出一个」：写 2 个读 3 次，第 3 次得 0 且 rx_req=0
> TC6 TX FIFO：发送中 tx_busy=1，但 tx_ready 仍为 1（可继续写）；
> 发送中排队的字节按序发出
> TC7 rx_full：不回读，一直写，RX FIFO 会满（2047 可用）且 STAT 报出来
> （TX 侧也有 2047 缓冲，所以"写进总线的字节数"约 4094，不是 2047）
> 顺带验 +0x10 RXREM 满时为 0
> TC8 只读寄存器写无效；TXWMK/RXWMK 可读写（+0x18/+0x1C）
> TC11 中断水位寄存器：复位值 = 排空/收满，irq_tx/irq_rx 电平随之变化
> TC9 TX FIFO 满：tx_ready=0；排走一帧后恢复 1；+0x0C TXREM 满 0 → 排走 ≥1
> TC11 FIFO 剩余容量/常量寄存器（+0x0C/+0x10/+0x14）的复位值与边界
>
> ⚠ 剩余容量的语义是 **空 = 2047、满 = 0**（"还能再装几个"），
> 不是"已经用了多少"；已用量 = FICAP - REM。见 uart_dev.v 文件头。

### 原第 303–309 行

> 一直写，直到 STAT 报 rx_full（或超时）
>
> ⚠ 每次写 DATA 前仍必须等 tx_ready：现在 tx_ready = TX FIFO 未满；
> 不等就写，会在 TX FIFO 满时丢字节（字节没发出去，也就不会环回进 RX）。
>
> 注意 k 不再是 ~2047：TX 侧也有 2047 字节缓冲，所以"已写进总线、还没
> 环回到 RX"的字节最多 ~2047 个，k 会到 ~4094（实测 4096）。

### 原第 347–350 行

> 改完水位后条件跟着移动：RX 已收 2047 >= 1 => irq_rx 必然为 1。
> ⚠ 这里**不判 irq_tx**：TC7 之后 TX 还在排空（DIV=1、一帧 20 拍），
> 队列和 tx_busy 每几拍都在变，单拍断言必然是 flaky。TX 水位的动态
> 行为由 run_uart_irq.sh 的端到端用例覆盖。

### 原第 363–366 行

> ⚠ DIV 调大（位周期 51 拍，一帧 510 拍）。DIV=1 时一帧只有 20 拍，比
> "读 STAT → 读 TXREM"这两笔总线事务还短：刚判到 tx_ready=0，下一次
> 读 TXREM 时发送器已经排走一个字节了，满状态根本观察不到（2026-11
> 实测就是这个假 FAIL，不是 RTL 问题）。

## `test-instr/autotest/uart_tx_irq.asm`

### 原第 1–29 行

> uart_tx_irq.asm -- irq5（UART TX 缓冲区"排空"水位）的最小 SoC 级验证程序
>
> 配合 uart_tx_irq_tb.v / run_uart_irq.sh。测的是"整条链"：
> 写 DATA -> TX FIFO 排空（TXWMK 复位值 = 2047 = 排空）
> -> uart_dev.irq_tx（**电平**）-> irq_map[5] -> intr_ctrl 挂 irqs[5]
> -> CPU 进 ISR @0x100 -> ISR 里 W1C 清挂起 -> iret 返回 -> **不再重入**
>
> 为什么"不再重入"：irq5 是电平（TX 排空时一直为 1），所以这里把
> isr_trig_type 的 bit5 配成 **1 = 上跳沿**——"一次发送完成事件"。若配成
> 电平，ISR 里 W1C 之后条件还在（FIFO 仍是空的），挂起位会被立刻重新置起；
> 电平模式下的规矩是 ISR 必须让条件消失（关 isr_en 或继续写数据）。
>
> 程序做四件事：
> 1) uart DIV=8（位周期 9 拍，一帧 90 拍）。**不能取 DIV=1**：CPU 写一个
> 字节要 ~60 拍（6 条指令），而 DIV=1 一帧只有 20 拍 —— 写第二个字节前
> TX 已经排空了，于是"每写一个字节就 drain 一次"，会看到 3 次
> tx_empty 上升沿（那是电平的正常语义，不是 bug）。DIV=8 让线速慢于
> CPU，FIFO 一直不空，整批只在最后 drain 一次 —— 这才是上板时的情形
> （DIV=233 一帧 2340 拍，CPU 一字节 ~66 拍）。
> 2) intr_ctrl：isr_addr[5]=0x100、isr_en=bit5、global_en=1，
> trig_type 的 bit5 配成 1（上跳沿）：把"电平水位"当成"完成事件"用。
> 3) 连写 3 个字节，然后轮询 STAT[5]（tx_empty）；
> 4) 看到 tx_empty=1 后写主程序证据字，然后自旋等 ISR。
>
> 结果（tb 用 memw 读）：
> 0x3F0 = 0x5A5A  主程序跑完，且确实看到过 tx_empty=1
> 0x3F4 = 0x0000_00A5  ISR 进来过（0xA5 是 16 位立即数能装下的小常量）

## `test-instr/autotest/uart_tx_irq_tb.v`

### 原第 1–27 行

> uart_tx_irq_tb.v -- irq5（UART TX 水位：复位值 = 排空）的最小 SoC 级验证（配合 uart_tx_irq.asm）
>
> 为什么需要这支 tb
> uart_dev_tb 只验到"STAT[5]/水位语义"；而"tx_empty 水位 -> irq_map[5]
> -> intr_ctrl 挂起 -> CPU 进 ISR -> iret"这条链横跨
> uart_dev / soc_v2 / intr_ctrl / CPU 四个模块，组件测试碰不到。这里用
> **一个存储器预装的程序 + 整颗 SoC**，把这条链端到端跑一遍。
>
> 判据（8 项）：
> 1. isr_addr[5] 配成了 0x100            —— MMIO 写到了正确的向量槽
> 2. nb_irq_lines[5] 至少出现 1 拍高     —— watermark 电平进到了中断线
> 3. ic.irqs[5] 被置起过                 —— intr_ctrl 采到了
> 4. pc 到过 0x100                       —— isr_entry 路由正确
> 5. **只进过 1 次 ISR**                 —— asm 把它配成上跳沿触发；
> 电平触发时 W1C 后会重入（特性，非 bug）
> 6. ISR 证据字 0x3F4 == 0xA5            —— ISR 真的执行了
> 7. 主程序证据字 0x3F0 == 0x5A5A        —— 主程序看到过 STAT[5]=1
> 8. 结束时 ic.irqs[5] == 0              —— ISR 的 W1C 生效且没有重新触发
>
> 用法：bash test-instr/autotest/run_uart_irq.sh（汇编 + 编译 + 根目录运行），
> 别单独跑 vvp（微码是相对仓库根的 ./data/*.hex）。
>
> 输出：每条 "  PASS/FAIL  <name>  <说明>"，最后
> "UART_IRQ SUMMARY: <n>/8 PASS, <m> FAIL" + "UART_IRQ RESULT: ..."

## `test-instr/autotest/use_csr_tb.v`

### 原第 1–28 行

> use_csr_tb.v -- 端到端：用**寄存器组**做上下文的抢占式多线程
>
> bash test-instr/autotest/run_use_csr.sh        <- 用这个，别单独跑 vvp
>
> 它验的是整条链：cproc -> qbe -> 汇编器 -> ld -> 微码 CPU -> 定时器中断
> -> **swctx 切组** -> 用户串口 uart1_tx
>
> 判据（都看物证，不信程序自报）
> 1. ctx 真的在两个线程组之间来回切（soc.cu.ctx_r 的轨迹里 1 和 2 都出现，
> 而且切换次数够多）。
> 2. 两条线程**都在**打印：th0 出 B/A，th1 出 D/C。
> 只出一条线程的字母就说明"没被抢占"，那是最常见的假绿。
> 3. 每条线程自己的字母**严格交替**。这一条是核心：
> use_csr 的 ISR **一条寄存器都不存**（见 threads/use_csr/tm_arch.asm 的
> `swctx r0`），现场全靠"切组"保住 —— 字母一旦乱掉，就是现场丢了。
> （handwr/ 那份要存 15 个寄存器才敢这么断言。）
> 4. 两个线程的输出在时间上**交错**，不是先跑完一个再跑另一个。
> 5. 全程 0 次总线违规。
>
> ⚠ 一条与本案无关的旧噪声（uart_dev 加了 TX FIFO 之后**基本消失**）：
> uart_putc 是"查 tx_ready -> 写 DATA"两步，中间被抢占就可能把一行写到
> 一半。现在 uart_dev 有 2047 字节的 TX FIFO（`tx_ready = ~tx_fifo_full`），
> 一次写 DATA 只是入队、不会因为"正在发帧"而丢字节；两条线程仍可能在**行**
> 级别交错（一行是多次 uart_putc），但那属于"输出交错"，不再是丢字符。
> 下面的断言仍按"容忍丢字符"的写法保留：只是不再需要真的容忍。

