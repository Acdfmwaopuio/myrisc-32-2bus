//=============================================================================
// auipc.asm -- 【auipc 取的是本条指令的地址，不是下一条】（配合 auipc_tb.v）
//
// 被测对象：tools/mcode_processor/mcode_srcs/09-auipc
//
//     `alu_op_add` & `abus_sel_past_pc` & `bbus_sel_uimm32` & rf_we
//
// ── 第一组：立即数形式，盯 `abus_sel_past_pc` ──────────────────────────
// 换成 `abus_sel_pc`（bus 4 = pc_pointing = **下一条**取指地址）编译也能过、
// 大部分程序也看不出问题 —— 但每一条 auipc 都会偏 4 字节。所以判据特意放在
// **非零地址**上，并且三个值互相印证：
//
//     地址      指令                 期望 rd            用错 bus 4 会得到
//     0x40      auipc r5, 0          0x00000040         0x00000044
//     0x44      auipc r6, 0          0x00000044         0x00000048
//     0x48      auipc r7, 0xFFFFF    0xFFFFF048         0xFFFFF04C
//
// 第三条取 0xFFFFF 是验证"负偏移靠 32 位加回绕表达"而不是靠符号扩展。
//   uimm32 = {instruct[31:12], 12'h0} 是**零扩展**的，所以
//     0xFFFFF -> 0xFFFFF000，加到 0x48 上 = 0xFFFFF048（即 0x48 - 4096）。
//
// 为什么不用 0x00 开头：CPU 复位后 PC=0，而寄存器堆复位后全是 0 ——
//   "r5 == 0" 分不清"auipc 算对了"和"这条指令压根没执行"。
//   所以先跳到 0x40，让三个期望值全是非平凡数。
//
// ── 第二组：PC 相对取符号地址（auipc + addi 一对）────────────────────
//     auipc rN, @sym          # REL_PCREL_HI20：高 20 位
//     addi  rN, rN, @sym      # REL_PCREL_LO12：低 12 位，**必须紧挨着上一行**
// 两条合起来 rd 正好等于 sym 的地址。两对分别测正、负位移：
//
//     @0x58  auipc r8, @target   target = 0x800，D = +0x7A8（跨 4KB 页边界）
//     @0x64  auipc r9, @symref   symref = 0x58， D = -12   （往回指，负位移）
//
// ⚠ 低位那条必须紧跟 auipc —— ldcore 会回看前 4 字节的 opcode 硬校验。
//   把它们拆开、或者 `addi` 前面不是 auipc，链接期直接报错（见
//   tools/assembler/test/test_runner.sh 的 test_auipc）。
//
// 期望值（必须与 auipc_tb.v 一致）：
//   check1 addr-of-auipc   mem[0x100] = 0x00000040
//   check2 neighbour       mem[0x104] = 0x00000044
//   check3 negative-imm    mem[0x108] = 0xFFFFF048
//   check4 pcrel-forward   mem[0x10C] = 0x00000800  (target，正位移)
//   check5 pcrel-backward  mem[0x110] = 0x00000058  (symref，负位移)
//=============================================================================

.org 0x00000000

_start:
        jal   r0, r0, @code         // 0x00  跳到 0x40，避开"PC=0 且寄存器全 0"的歧义

// ── 第一组：被测点（立即数形式）────────────────────────────────────
.org 0x00000040
code:
        auipc r5, 0                 // 0x40  r5 = 0x40
        auipc r6, 0                 // 0x44  r6 = 0x44
        auipc r7, 0xFFFFF           // 0x48  r7 = 0x48 - 4096 = 0xFFFFF048

        sw    r5, 0x100(r0)         // 0x4C  见证字 1
        sw    r6, 0x104(r0)         // 0x50  见证字 2
        sw    r7, 0x108(r0)         // 0x54  见证字 3

// ── 第二组：PC 相对取符号地址 ───────────────────────────────────────
symref:
        auipc r8, @target           // 0x58  高 20 位（目标在后面）
        addi  r8, r8, @target       // 0x5C  低 12 位 —— 必须紧跟上一行
        sw    r8, 0x10C(r0)         // 0x60  见证字 4

        auipc r9, @symref           // 0x64  高 20 位（目标在前面 = 负位移）
        addi  r9, r9, @symref       // 0x68  低 12 位 —— 必须紧跟上一行
        sw    r9, 0x110(r0)         // 0x6C  见证字 5

fin:
        beq   r0, r0, @fin          // 0x70  自循环：tb 见到它就收工

// ── 远端目标：让第一对跨一个 4KB 页边界 ─────────────────────────────
.org 0x00000800
target:
        nop                         // 0x800
