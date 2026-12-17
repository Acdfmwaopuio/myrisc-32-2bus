# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `tools/assembler/test/test.asm`

### 原第 4–7 行

> multiline
> comment

## `tools/assembler/test/test_array.asm`

### 原第 1–10 行

> head:r1 ptr:r2 val:r3 (ptr - head):r4 (const)10:r5
> int *head = (int*)0x40, *ptr = head, val = 0;
> while(ptr - head != 10)
> {
> ptr = val;
> ptr++;
> val++;
> }

## `tools/assembler/test/test_bge_ble.asm`

### 原第 7–10 行

> TEST_END
> EXPECT: opcode 0x25 for bge, 0x26 for ble
> bge: 25 80 49 08  (offset = target1 - pc = 0x10 - 0x08 = 8)
> ble: 26 50 46 04  (offset = target2 - pc = 0x18 - 0x14 = 4)

## `tools/assembler/test/test_runner.sh`

### 原第 2–7 行

> MyRISC-32 汇编器自动化测试
>
> 用法: ./test/test_runner.sh          # 运行所有测试
> ./test/test_runner.sh <类别>  # 运行指定类别
>
> 退出码: 全部通过=0, 有失败=1

### 原第 248–255 行

> call 伪指令：必须展开成 **PC 相对** 的 `jal`，且 @label 解析出的目标要对。
> 历史：它曾经是 `jalr r1, r0, @label`。@label 回填的是 PC 相对偏移 S−P
> （见 src/../ldcore.c apply_relocations），而 jalr 的基址是**寄存器**
> （PC = rs1 + imm）—— 于是 PC 变成 `label − 本条地址`，调用点不在地址 0
> 就必然跳错；子程序前面恰好是空指令时还会"顺着掉进去"，看着像是对的。
> 2026-10-02 改成 `jal r1, r0, @label`。这里做**汇编期**的廉价拦截；
> 真跑起来的回归是仓库根的 `make jal-tb`（tops/dbg/prog/jal_call.s
> 用的就是 call/ret 伪指令）。

### 原第 282–289 行

> j 伪指令（2026-10-11 加）：无条件跳转 = `jal r0, r0, @label`。
> 三件事一起盯：
> 1) 和手写形式**逐字节相同**（纯文本展开，不许有任何差别）；
> 2) 不写链接寄存器（第一操作数是 r0）—— 写错成 r1 就成了 call，
> 会把 ra 踩掉，而且跳转本身还是对的，看反汇编才发现；
> 3) `j t0, label` 必须**硬报错**。本机 `jal` 是
> `PC = past_pc + simm32 + R[rs1]`，若模板放行 rs1 就会写出
> "PC 相对 + 寄存器偏移" 那种形态 —— 和 jalr 的 @label 同类陷阱。

### 原第 358–363 行

> `label + N` —— 重定位带 addend。
>
> 这条语法不是锦上添花：C 编译器访问常量下标的全局数组时发的就是
> `lui rd, sym+off` / `addi rd, rd, sym+off`。addend 丢了，`&sec[13]` 会被
> 编成 `&13`（读回随机内存），而且**汇编/链接全程不报错** —— 所以必须有测试
> 盯住字节层面的编码，光看"能编过"没有意义。

### 原第 367–371 行

> sec 落在 0x800，取 sec+8 = 0x808：
> lui  r3, ...      uimm20 = (0x808 + 0x800) >> 12 = 1   -> 05 13 00 00
> addi r3, r3, ...  simm   = 0x808 符号扩展 = -2040(0xF808) -> 01 33 08 F8
> 这条同时盯住 HI20 的 +0x800 补偿和 LO12 的符号扩展必须用**加了 addend
> 之后**的地址来算 —— 二者不一致就是经典的高位/低位错配。

### 原第 445–450 行

> auipc —— 编码与 lui **逐位同形**，语义却是 PC 相对。
>
> 这里只盯**汇编期**的字节：word = (imm20 << 12) | (rd << 8) | 0x09。
> "rd 等于本条指令地址" 是 RTL 的事，靠
> test-instr/autotest/run_auipc.sh（那里有负例：把微码的 abus_sel_past_pc
> 换成 abus_sel_pc，三个见证字会各偏 4）。

### 原第 458–461 行

> 期望（小端字节序）：
> r5 ,0x12345 -> 12345509
> r0 ,0       -> 00000009
> r15,0xFFFFF -> FFFFFF09   （imm 零扩展，0xFFFFF<<12 = 0xFFFFF000）

### 原第 491–502 行

> ── PC 相对取符号地址的一对 ─────────────────────────────────────
> auipc rN, @sym        REL_PCREL_HI20
> addi  rN, rN, @sym    REL_PCREL_LO12（必须紧跟上一行）
> 这个用例的数是手算过、也上过仿真（run_auipc.sh 的 check4/check5）的。
> **故意放在地址 0**：`.bin` 输出会把 .org 的空洞压掉（只写真实字节，
> 不是稀疏文件），所以 `od -j 0x40` 跳洞是读不到的。
> 本用例同时覆盖两条边：
> D  = 0x800 - 0 = 0x800
> hi = (0x800 + 0x800) >> 12 = 1        <- hi != 0
> lo = 0x800 - (1<<12) = -0x800         <- lo < 0
> -> 09 15 00 00   (auipc r5, 0x00001)
> 01 55 00 f8   (addi  r5, r5, -0x800)

### 原第 538–541 行

> 正的对照组：两行**都**带 +4 时应该正常，且 rd == &target + 4
> D = (0x800+4) - 0 = 0x804；hi = (0x804+0x800)>>12 = 1；lo = 0x804-0x1000 = -0x7FC
> -> 09 15 00 00   auipc r5, 1
> 01 55 04 F8   addi  r5, r5, -0x7FC

### 原第 563–571 行

> la / lla —— 汇编器伪指令，把"取符号地址"的两种语义分开：
> la  rd, label -> auipc + addi（**PC 相对 / PIC**，C 后端用这个）
> lla rd, label -> lui  + addi（**绝对地址 / 位置相关**，只给写死的绝对地址用）
>
> 这组测试盯三件事：
> ① la 展开后与手写 auipc+addi 逐字节相同（qbe 以前自己拼那两行）；
> ② lla 展开后与手写 lui+addi 逐字节相同；
> ③ 两者都**不允许**把 @ 写进标签（@ 是 PC 相对记号，写错会变成别的意思，
> 这里靠下一层 lui/auipc 的解析硬报错，不静默放过）。

### 原第 575–581 行

> target @ 0x800，本条指令 @ 0：
> la : D = 0x800-0 = 0x800；hi = (D+0x800)>>12 = 1；lo = -0x800
> -> 09 15 00 00  auipc r5, 1
> 01 55 00 f8  addi  r5, r5, -0x800
> lla: hi = (0x800+0x800)>>12 = 1；lo = -0x800
> -> 05 16 00 00  lui   r6, 1
> 01 66 00 f8  addi  r6, r6, -0x800

### 原第 644–651 行

> 数据伪指令：.byte/.short/.word/.quad 的宽度、.balign 的对齐，
> 以及"不认识的伪指令"和"数据段的符号操作数"必须**硬报错**。
>
> 这组测试的由来（2026-10-06）：`.quad` 原来在 lexer 里不认识，而 parser 对
> 未知的 `.directive` 是**静默跳过**的（连操作数一起）—— 于是 qbe 给 long long
> 全局量和"文件作用域初始化指针"（`char *tbl[] = {..}`）发的 `.quad` 一个字节
> 都不发。后果不只是"值是 0"，是**布局错乱**：后面的符号直接顶上来，两个全局量
> 落到同一个地址，而汇编/链接全程没有任何提示。

### 原第 655–659 行

> 宽度 + 小端 + .balign 真的补字节：
> a: .quad 0x1122334455667788 -> 88 77 66 55 44 33 22 11   (8 字节)
> b: .short 0xBEEF            -> EF BE                      (2 字节，共 10)
> c: .balign 4                -> 10 补到 12：00 00
> .byte 0xAA               -> AA

### 原第 821–824 行

> CSR 家族伪指令：纯文本展开成 csrr / csrrw（CTX = CSR 0）。
> ⚠ 旧版 `swctx rs1, simm` 的**偏移形式没有** —— `csrrw` 的 12 位立即数槽
> 被 CSR 号占了，而"先 addi 再 swctx"需要一个临时寄存器，伪指令悄悄改掉
> 一个通用寄存器是不可接受的。真需要偏移就手写 `addi rT, rX, k` + `swctx rT`。

### 原第 840–843 行

> 多给操作数必须硬报错。模板引擎是"每遇到一个占位符就取下一个操作数"，
> 多出来的**静默丢掉** —— 于是 `mv r1, r2, r3` 变成 `addi r1, r2, 0`、
> `swctx r1, 5` 变成"切到 R[1]"并丢掉 5。这类"少干了一件事却看不出来"
> 的错最难查，所以硬报。

