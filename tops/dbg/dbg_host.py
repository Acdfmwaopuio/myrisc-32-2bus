#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""dbg 主机工具 —— 通过板载串口和硬件调试模块（tops/dbg/dbg.v）对话

两件事都在这个脚本里：
    1. 验收自检：链路 / 停机互斥 / RAM 读写自检
    2. 分时换程序：把多支程序分别下载进 RAM 各跑 N 秒（"换程序不重综合"的现场演示）

链路
----
    PC --USB--> 板载调试器 --pin 70/69--> FPGA 的 dbg_rx / dbg_tx

    115200 是板级顶层里 dbg_reload 的值换算出来的（13.5MHz / 117）。
    若用 `make user_flags="-D CLK_27M"` 重新综合过，波特率不变（那边换成了 233），
    不用改本脚本。

⚠ 板载 BL616 有**两个角色**，别搞混
------------------------------------
    1. USB-UART 桥：默认状态，主机 <-> FPGA 的 dbg_rx/dbg_tx 透传，
       本脚本要的就是这个。
    2. BL616 **自己的 shell**：在串口上按 Ctrl+X Ctrl+C 回车就进去了，提示符
       `TangNano20K />`（里面有 pll_clk / chip_id / choose / reboot ...）。
       ⚠ 进了控制台，FPGA 的 UART 就**不通**了 —— 主机发的二进制帧会被 shell
       当命令吃掉，症状是 PING 一直失败、或者回一堆 ANSI 转义（`ESC[0m`）。

    这个坑很好踩：进去配一次 MS5351 的 `pll_clk`，忘了退出来就一直是这样，
    而且报错看起来像"端口/波特率不对"，方向完全错。
    本脚本打开串口后会**先自检**；是控制台就自动敲一次 `choose uart` 切回透传，
    切不回来再明确报错、告诉你怎么手动处理。

协议（与 tops/uart-mem 同一套，小端）
------------------------------------
    请求 10 字节: op(1) | addr(4) | data(4) | sum(1)
    响应  6 字节: status(1) | data(4) | sum(1)
    sum = 帧内除 sum 自身以外所有字节之和 & 0xFF

    0x00 PING      data = 0x0011_4514
    0x10 LB        data = {24'h0, mem[addr]}
    0x20 SB        写一个字节，data = {24'h0, 写入值}
    0x30 HALT      掐停 CPU 时钟（状态保留）
    0x31 RESUME    放开时钟，原地继续
    0x32 RESET     CPU 复位并从 PC=0 重跑
    0x40 BURST_W   addr=基址、data=长度；随后 len 个字节流式写入
                   响应 data = {收到的字节数[15:0], 16 位累加和[15:0]}
    0x04 CON       P3.5：取一个调试控制台字符（程序用 CSR 15 打的字）
                   响应 data = {丢弃计数[15:0], 7'h0, pending, 字符[7:0]}
                   ⚠ **读清**、非幂等：失败时不要整笔重发（见 Dbg.con_read）

    status: 00 OK / 01 SUM_ERR / 02 BAD_OP / 03 TMO / 04 BAD_ADDR / 05 NOT_HALT
            06 OWN（地址译码到了，但设备归 DMA 独占）

    ⚠ 地址不再受"RAM 窗口"限制：DM 挂在主机口 0（就是 CPU 那个口），所以它和
      CPU 一样既能访问内存也能访问 MMIO，可用与否由北桥的译码表当场判定 ——
      LB/SB 到 0xFFFF_F800（GPIO）现在是**可以**的，而落到未分配的空洞
      （0x0000_8000-0xFFFF_7FFF、或 MMIO 里没译码的槽）仍回 BAD_ADDR。
      代价是**读写 MMIO 有副作用**（读 UART DATA 会弹 RX FIFO，写 intr_ctrl
      会触发中断），见 dbg.v 文件头。

为什么要整笔重传
----------------
    板载串口没有 CRC、没有差分，实测会偶发单字节错位（tops/uart-mem/test_mem.py
    顶部记录了现象）。这里所有命令都是可整体重发的幂等操作，所以失败就整笔重发。

    但**流式块失败之后必须先等 DM 的字节间超时到点**再重发：丢字节时 DM 还在
    P_RXL 等第 len 个字节，这时把重发的请求帧发过去，它的头几个字节会被当成
    上一块的残余载荷吃掉，于是越重越乱。dbg.v 的 TMO_BURST 是 1600 个位周期
    （13.5MHz/115200 下约 14ms），这里统一等 50ms。

它测什么
--------
    [1] PING                        链路通不通、帧格式/字节序对不对
    [2] 运行中 LB/SB -> NOT_HALT     DM 的总线互斥保护生效（CPU 跑着时不许抢总线）
    [3] HALT 之后总线才可用          停机是真的停住了（否则 [4][5] 都会回 NOT_HALT）
    [4] RAM 字节读写自检             含 byte_en 隔离与"不许别名"两条，专抓整字被写
    [5] BURST_W 下载程序             字节数与 16 位累加和要和主机侧算的一致
    [6] 逐字节回读比对               下载进去的东西和本地镜像完全一致
    [7] RESET -> 跑起来              人眼确认：下载的程序真的在跑
    [8] 跑起来之后又回 NOT_HALT     放开时钟是真的放开了（对称于 [2]）

    [5]~[8] 对**每一支**程序各做一遍，也就是"分时换程序"：每支都是
        HALT -> 流式下载 -> 逐字节回读校验 -> RESET -> 跑 N 秒。
        默认那两支里的 prog/blink_2x.s 与 tops/blinky/gpio_blink.s **只差 2 个字节**
        （偏移 10 和 30 的延时立即数 02->01，两份都是 44 字节），所以 LED 节奏的变化
        只可能来自那一笔下载 —— 这是"换程序不重综合"最直观的现场演示：全程同一个
        比特流，没有烧板。
        （prog/blink_half.s 不是这个关系：它 48 字节、延时改成用 jal/jalr 调子程序，
          顺带还是 jal 返回地址的活体检查。）

    --dark 会追加一条最能说明问题的判定测试：往 RAM 下载全 0 再 RESET，
    LED 应该**停止闪烁**（因为全 0 指令是取指公操作，程序再也不写 gpio 了）；
    跑完自动把真镜像装回去，LED 恢复闪。这条不依赖任何机器码语义，纯看现象，
    是"RAM 里的内容真的决定了 CPU 在跑什么"的直接证据。

用法
----
    python3 tops/dbg/dbg_host.py                       # 默认 /dev/ttyUSB1，两支程序各 5 秒
    python3 tops/dbg/dbg_host.py --secs 8              # 每支跑 8 秒
    python3 tops/dbg/dbg_host.py --prog a.s --prog b.s # 换成自己的程序（可重复）
    python3 tops/dbg/dbg_host.py --dark                # 追加全 0 判定测试
    python3 tops/dbg/dbg_host.py --restore             # 跑完把 gpio_blink 装回去
    python3 tops/dbg/dbg_host.py --no-download         # 只验链路与 RAM 自检

    # 直接下载 C 程序（现场走 cproc -> qbe -> 汇编器，仍然不重新综合）
    python3 tops/dbg/dbg_host.py --prog tops/dbg/prog/breath_dma.c --secs 20
"""

import argparse
import os
import subprocess
import sys
import time

try:
    import serial
    from serial.tools import list_ports
except ImportError:
    sys.exit("需要 pyserial：pip install pyserial")

# ---------------------------------------------------------------- 协议常量
OP_PING   = 0x00
OP_LB     = 0x10
OP_SB     = 0x20
OP_HALT   = 0x30
OP_RESUME = 0x31
OP_RESET  = 0x32
OP_BW     = 0x40
# ---- P3 新增（doc/debug-system-design.md §2.3）----
OP_ID     = 0x01
OP_STAT   = 0x02
OP_DMCFG  = 0x03
# P3.5 调试控制台：取走一个字符（**读清**，非幂等 —— 见 Dbg.con_read）
OP_CON    = 0x04
OP_RREG   = 0x11
OP_WREG   = 0x21
OP_SETPC  = 0x33
OP_STEP   = 0x34
OP_RUNTO  = 0x35
OP_ABORT  = 0x36
OP_BR     = 0x41
OP_REGDMP = 0x42
OP_BPSET  = 0x50
OP_BPCLR  = 0x51
OP_BPCTL  = 0x52
OP_BPADDR = 0x53

ST_OK       = 0x00
ST_SUM_ERR  = 0x01
ST_BAD_OP   = 0x02
ST_TMO      = 0x03
ST_BAD_ADDR = 0x04
ST_NOT_HALT = 0x05
# 地址确实译码到了设备，但那设备这会儿归 DMA 独占（DM 是主机口 0，
# 它的访问权和 CPU 一样，所以 CPU 碰不了的东西它也碰不了）。
ST_OWN      = 0x06
ST_RDONLY   = 0x07   # 写只读项（r0 / PC 那一窗）
ST_RUN_TMO  = 0x08   # 运行看门狗超时
ST_ABORT    = 0x09   # 主机打断
# 异步事件帧的 status：**任何 status >= 0x80 的帧都是事件，不是响应**。
# 现有状态码全在 0x00-0x09，两个集合不重叠，所以不需要给帧加序号。
ST_EVT      = 0x80

ST_NAME = {ST_OK: "OK", ST_SUM_ERR: "SUM_ERR", ST_BAD_OP: "BAD_OP",
           ST_TMO: "TMO", ST_BAD_ADDR: "BAD_ADDR", ST_NOT_HALT: "NOT_HALT",
           ST_OWN: "OWN", ST_RDONLY: "RDONLY", ST_RUN_TMO: "RUN_TMO",
           ST_ABORT: "ABORT", ST_EVT: "EVENT"}

# 停机原因（STAT 的 data[15:8]）
R_NONE      = 0
R_HOST_HALT = 1
R_BP_PC     = 2
R_WP_WRITE  = 3
R_WP_READ   = 4
R_STEP_DONE = 5
R_RESET     = 6
R_RUN_TMO   = 7
R_ABORT     = 8
R_NAME = {R_NONE: "RUNNING", R_HOST_HALT: "HALT", R_BP_PC: "BP_PC",
          R_WP_WRITE: "WP_WRITE", R_WP_READ: "WP_READ",
          R_STEP_DONE: "STEP", R_RESET: "RESET",
          R_RUN_TMO: "RUN_TMO", R_ABORT: "ABORT"}

# 状态口索引（RREG / REGDMP 的 idx），与 doc §3.4 的表一一对应
REG_IDX = {"pc": 0x10, "cur_pc": 0x11, "mpc": 0x12, "opcode": 0x13,
           "ctrl": 0x14, "ir": 0x15, "flags": 0x16, "cpustat": 0x17,
           "iret": 0x18, "dtmp0": 0x19, "dtmp1": 0x1A, "alu_res": 0x1B,
           "bus_addr": 0x1C, "bus_wdata": 0x1D, "bus_ctl": 0x1E,
           "isr_entry": 0x1F}

# 断点类型 / 步进粒度
BP_PC, BP_WR, BP_RD = 0, 1, 2
G_CYCLE, G_MICRO, G_INST = 0, 1, 2

PING_MAGIC = 0x00114514

# 内存窗口上界（不含）。⚠ 这只是**内存**那一块的上界，**不是** DM 能访问的
# 上界 —— DM 现在内存和 MMIO 一视同仁，能不能访问由北桥的译码表当场决定。
# 这个常量留着是给"程序镜像必须落在 RAM 里"这类**语义上属于内存**的判断用的。
# 2026-10-17：data1-4 由 4K 加深到 8K，RAM 变成 0x0000-0xBFFF（48K）。
RAM_LIMIT = 0x0000C000

# MMIO 窗口起点（含）。落到这里的访问不是"内存"，读写都可能有副作用：
#   读 UART 的 DATA 会把 RX FIFO 弹掉；写 intr_ctrl 的 +0x10 会触发中断；
#   写 bus_ctrl_reg 会改设备所有权。主机侧要据此给出提醒。
MMIO_BASE = 0xFFFF_8000

# 必须 > dbg.v 的 TMO_BURST（1600 个位周期 ≈ 14ms @13.5MHz/115200）。
# 流式块失败后要等 DM 自己超时退出 P_RXL，再重发整条。
BURST_TMO_S = 0.05


def sum8(bs):
    return sum(bs) & 0xFF


def frame(op, addr=0, data=0):
    """组一个 10 字节请求帧（小端）"""
    b = [op,
         addr & 0xFF, (addr >> 8) & 0xFF, (addr >> 16) & 0xFF, (addr >> 24) & 0xFF,
         data & 0xFF, (data >> 8) & 0xFF, (data >> 16) & 0xFF, (data >> 24) & 0xFF]
    return bytes(b + [sum8(b)])


# ------------------------------------------------------------------ BL616 自检
# 判断"对面是 BL616 控制台"的标志串。
CONSOLE_MARKS = (b"TangNano20K />", b"command not found", b"shell commands list")

# 从 BL616 控制台切回 UART 透传：敲 `choose uart`。
#
# ⚠ **不是** "Ctrl+X Ctrl+C 回车"。板上实测（2026-09-30，Tang Nano 20K）：
#     * 进控制台：0x18 / 0x03 / 0x0d 要**分三次写、中间留 ~0.15s**；
#       一次 write 把三个字节连在一起发，进不去。
#     * 出控制台：真正起作用的是 `choose uart` —— 它把 BL616<->FPGA 的链路模式
#       设回 uart，提示符随之消失。只发 Ctrl+X Ctrl+C 回车是**出不来**的
#       （shell 把 ^C 当普通字符回显，然后继续待在控制台）。
#   这个问题第一次排查时被误导过：当时先发了 `choose uart`、紧接着发
#   Ctrl+X Ctrl+C，于是误以为后者是钥匙。以本文件的实测结论为准。
CONSOLE_BACK = b"choose uart\r"


def probe_bl616_console(ser, wait=0.6):
    """发一个回车，看对面是不是 BL616 自己的 shell。

    是 -> 返回收到的那段文本；不是（串口透传 / 没反应）-> 返回 b""。

    ⚠ 这个探测**不会**把 DM 卡住：孤立的 0x0D 会被 DM 当成"半截帧"，
      但它帧内超时只有 TMO_FRAME_BITS=16 个位周期（115200 下约 0.14 ms），
      自己就丢掉了，随后回到 P_IDLE —— 比我们这里 0.6 s 的等待短得多。
    """
    ser.reset_input_buffer()
    ser.write(b"\r")
    ser.flush()
    t0 = time.time()
    d = b""
    while time.time() - t0 < wait:
        n = ser.in_waiting
        if n:
            d += ser.read(n)
        else:
            time.sleep(0.02)
    return d if any(m in d for m in CONSOLE_MARKS) else b""


# ---------------------------------------------------------------- 主机侧
class Dbg:
    def __init__(self, port, baud, tries, verbose):
        self.baud = baud
        self.tries = tries
        self.verbose = verbose
        self.tmo_resp = 0.5          # 一笔响应最多等这么久（含 USB 往返）
        # 流式读的载荷要比单笔响应宽得多（16K 字节 @115200 ≈ 1.5s）
        self.tmo_stream = 8.0
        try:
            self.ser = serial.Serial(port, baud, timeout=0.05)
        except serial.SerialException as e:
            others = "\n    ".join(
                "%s  %s" % (p.device, p.description) for p in list_ports.comports())
            sys.exit("打不开 %s：%s\n  当前可见串口：\n    %s\n"
                     "  （Tang Nano 20K 板载 BL616 出两个口，UART 那个通常是\n"
                     "    /dev/ttyUSB1；`ls -l /dev/serial/by-id/` 里\n"
                     "    if01-port0 是 UART 通道，if00-port0 是 JTAG）"
                     % (port, e, others))
        self.n_retry = 0
        self._check_bl616_console()

    def _check_bl616_console(self):
        """开机自检：对面是 FPGA 的串口透传，还是 BL616 自己的 shell？

        不做这一步的话，控制台会以"PING 失败"的样子暴露出来，很容易被误判成
        端口号 / 波特率不对 —— 而真正收到的是 ANSI 转义 + `TangNano20K />`。
        """
        seen = probe_bl616_console(self.ser)
        if not seen:
            return
        print("!! 串口对面是 BL616 调试器**自己的控制台**，不是 FPGA 的串口透传：")
        print("     %r" % seen[:100])
        print("   控制台里 FPGA 的 UART 是不通的（二进制帧会被 shell 当命令吃掉），")
        print("   多半是之前进去配过 pll_clk / chip_id 没退出来。")
        print("   自动发送 `choose uart`，尝试切回 UART 透传 …")
        self.ser.reset_input_buffer()
        self.ser.write(CONSOLE_BACK)
        self.ser.flush()
        time.sleep(0.8)
        self.ser.reset_input_buffer()
        if probe_bl616_console(self.ser):
            sys.exit(
                "   仍在 BL616 控制台里，自动切换没成功。请手动处理：\n"
                "     * 用串口终端打开 %s，敲 `choose uart` 回车；\n"
                "       （提示符 `TangNano20K />` 消失 = 回到 FPGA 透传）\n"
                "     * 然后重跑本脚本。"
                % self.ser.port)
        print("   已切回 UART 透传。")

    def drain(self, t=0.05):
        """丢掉半截/错位的残留字节。

        不丢的话，上一笔剩下的几个字节会被当成下一笔响应的开头，一路错位下去 ——
        实测里"偶发错误"很容易因此变成"连续几笔都对不上"。
        """
        t0 = time.time()
        while time.time() - t0 < t:
            if not self.ser.read(64):
                time.sleep(0.001)

    def _read_n(self, n, timeout):
        buf = b""
        t0 = time.time()
        while len(buf) < n and time.time() - t0 < timeout:
            buf += self.ser.read(n - len(buf))
        return buf

    def _raw(self, payload, timeout):
        self.ser.reset_input_buffer()
        self.ser.write(payload)
        self.ser.flush()
        return self._read_n(6, timeout)

    def _ok_resp(self, r):
        return len(r) == 6 and sum8(r[:5]) == r[5]

    def cmd(self, op, addr=0, data=0, tries=None):
        """一笔请求 -> (status, data, 尝试次数)；帧坏/超时返回 (None, None, n)"""
        tries = tries or self.tries
        r = b""
        for i in range(1, tries + 1):
            r = self._raw(frame(op, addr, data), self.tmo_resp)
            if self.verbose:
                print("      tx=%s rx=%s" % (frame(op, addr, data).hex(), r.hex() or "(无)"))
            if self._ok_resp(r):
                if i > 1:
                    self.n_retry += i - 1
                return r[0], int.from_bytes(r[1:5], "little"), i
            self.drain()
        self.n_retry += tries - 1
        return None, None, tries

    # ---- 语义化的几个 ----
    def ping(self):
        return self.cmd(OP_PING)

    def halt(self, sync=False):
        """停机。`sync=True` 让 DM 跑到下一个 `mpc==4`（指令边界）再停 ——
        停点可复现，`reg pc` 才有意义；异步停则可能停在总线忙的微步上。"""
        return self.cmd(OP_HALT, 1 if sync else 0)

    def resume(self):
        return self.cmd(OP_RESUME)

    def reset(self, stay_halted=False):
        """复位。默认复位后**继续跑**（与加调试之前一致）；`stay_halted=True`
        让 CPU 停在 PC=0 等主机（`flags[1]`）。"""
        return self.cmd(OP_RESET, 2 if stay_halted else 0)

    def lb(self, addr):
        return self.cmd(OP_LB, addr)

    def sb(self, addr, val):
        return self.cmd(OP_SB, addr, val & 0xFFFFFFFF)

    def burst_w(self, base, payload, tries=None):
        """流式写一段连续字节。返回 (count, sum16, 尝试次数, 最后一次 status)

        请求帧和载荷**一次 write 出去**：不给中间留空隙，DM 那边就不必靠长超时兜。
        """
        tries = tries or self.tries
        req = frame(OP_BW, base, len(payload))
        tmo = 1.0 + len(payload) * 10.0 / self.baud
        status = None
        for i in range(1, tries + 1):
            r = self._raw(req + payload, tmo)
            if self.verbose:
                print("      burst tx=%d+%d rx=%s" % (len(req), len(payload), r.hex() or "(无)"))
            if self._ok_resp(r):
                status = r[0]
                if status == ST_OK:
                    d = int.from_bytes(r[1:5], "little")
                    if i > 1:
                        self.n_retry += i - 1
                    return (d >> 16) & 0xFFFF, d & 0xFFFF, i, status
            # 失败：DM 可能还卡在 P_RXL 等剩余的载荷，等它自己超时退出再重发整条
            time.sleep(BURST_TMO_S)
            self.drain()
        self.n_retry += tries - 1
        return None, None, tries, status

    # ---- P3：执行控制 / 状态口 / 断点（doc §2.3 / §3.4 / §3.5 / §3.7）----
    def read_frame(self, timeout=None):
        """读一帧（6 字节）-> (status, data)，坏帧/超时返回 (None, None)。

        用于接**异步事件帧**：status >= ST_EVT 就说明这不是谁要的响应，
        而是目标主动报的"我停了"。见 ST_EVT 的说明。
        """
        r = self._read_n(6, timeout or self.tmo_resp)
        if self._ok_resp(r):
            return r[0], int.from_bytes(r[1:5], "little")
        return None, None

    def con_read(self):
        """取一个调试控制台字符（0x04 CON）-> (status, pending, char, dropped)。

        响应 data = {丢弃计数[15:0], 7'h0, pending, 字符[7:0]}。

        ⚠ 这是协议里**唯一一条非幂等命令**（读清 / FIFO 出队那一类）：
        pending=1 的那一次就把字符取走了。所以这里**不做整笔重传** ——
        响应帧坏了只丢这一个字符，绝不重发（重发会把主机的状态机
        和服务端搞成"读到的是下一个字符"那种错位）。
        调试输出丢一个字符可以接受；这也正是它和别的命令"失败整笔重发"
        规矩不同的原因（doc/debug-system-design.md §3.8）。
        """
        r = self._raw(frame(OP_CON, 0, 0), self.tmo_resp)
        if not self._ok_resp(r):
            return None, False, 0, 0
        d = int.from_bytes(r[1:5], "little")
        return r[0], bool((d >> 8) & 1), d & 0xFF, (d >> 16) & 0xFFFF

    def id(self):
        st, d, n = self.cmd(OP_ID)
        if d is None:
            return st, None, n
        return st, {"caps": (d >> 16) & 0xFFFF,
                    "major": (d >> 8) & 0xFF, "minor": d & 0xFF}, n

    def stat(self):
        """读状态字。**不碰总线，跑着的时候也能问** —— 轮询停机就靠它。"""
        st, d, n = self.cmd(OP_STAT)
        if d is None:
            return st, None, n
        return st, {
            "raw": d,
            "stop_code": (d >> 16) & 0xFFFF,
            "stop_reason": (d >> 8) & 0xFF,
            "halted": bool(d & (1 << 7)),
            "cpu_rst": bool(d & (1 << 6)),
            "at_boundary": bool(d & (1 << 5)),
            "watchdog": bool(d & (1 << 4)),
            "bp_hit_mask": d & 0xF,
        }, n

    def rreg(self, idx):
        return self.cmd(OP_RREG, idx)

    def wreg(self, idx, val):
        return self.cmd(OP_WREG, idx, val & 0xFFFFFFFF)

    def setpc(self, addr):
        return self.cmd(OP_SETPC, addr)

    def step(self, n=1, gran=G_INST):
        """阻塞式单步：回来时 CPU 已经停在新边界上。"""
        return self.cmd(OP_STEP, n, gran)

    def runto(self, addr, slot=3):
        """临时断点 + 自由运行；命中靠轮询 STAT 或等异步事件帧。"""
        return self.cmd(OP_RUNTO, addr, slot)

    def abort(self):
        """Ctrl-C：把正在跑的目标停下来。"""
        return self.cmd(OP_ABORT)

    def dmcfg(self, wd_max=0):
        """运行看门狗上限（clk 拍），0 = 关。"""
        return self.cmd(OP_DMCFG, wd_max)

    def bp_set(self, addr, typ=BP_PC, slot=0, enable=True, temp=False):
        d = ((slot & 3) | ((typ & 3) << 16)
             | (int(bool(enable)) << 20) | (int(bool(temp)) << 21))
        return self.cmd(OP_BPSET, addr, d)

    def bp_clr(self, slot=0):
        return self.cmd(OP_BPCLR, 0, slot)

    def bp_ctl(self, slot=0):
        return self.cmd(OP_BPCTL, slot)

    def bp_addr(self, slot=0):
        return self.cmd(OP_BPADDR, slot)

    def _stream_read(self, op, a, n, unit):
        """流式读的公共部分：头(6) + 载荷 + 尾{status,sum}(2)。"""
        self.ser.reset_input_buffer()
        self.ser.write(frame(op, a, n))
        self.ser.flush()
        hdr = self._read_n(6, self.tmo_resp)
        if not self._ok_resp(hdr):
            self.drain()
            return None, b""
        ln = int.from_bytes(hdr[1:3], "little")
        body = self._read_n(ln + 2, self.tmo_stream)
        payload, tail = body[:ln], body[ln:]
        if len(body) != ln + 2 or (sum(payload) & 0xFF) != tail[1]:
            self.drain()
            return None, b""
        out = b""
        if unit == 4:
            out = bytes(b for w in (payload[i:i + 4] for i in range(0, ln, 4))
                        for b in w)
        return tail[0], payload

    def burst_r(self, base, n):
        """内存流式读 -> (status, bytes)。

        ⚠ 载荷是**裸字节**、校验和放在载荷**之后**（写方向能放头里，读方向
        只能一边发一边算）。DM 中途遇到坏地址会补 0 并置粘滞状态，全部发完之后
        在尾字节报出来 —— 所以**不能只看头**。
        """
        return self._stream_read(OP_BR, base, n, 1)

    def regdump(self, base=0x00, cnt=0x20):
        """一次流式读回一段 CPU 状态字 -> (status, [words])。

        `info registers` / GDB 的 `g` 走这条：32 个字一次拿完，
        不用发 32 个来回（那要 45ms，刷新界面会明显卡）。
        """
        st, payload = self._stream_read(OP_REGDMP, base, cnt, 1)
        if st is None:
            return None, []
        return st, [int.from_bytes(payload[i:i + 4], "little")
                    for i in range(0, len(payload), 4)]

    def read_all_regs(self):
        """返回 (status, [r0..r15, PC, CUR_PC, ...]) —— 0x00..0x1F 共 32 个字。"""
        return self.regdump(0x00, 0x20)


# ---------------------------------------------------------------- hex 解析
def load_hex(path):
    """读汇编器输出的 byte-level hex（带 @addr 与 // 注释），返回 {addr: byte}

    这就是 virt_sram.v 用 $readmemh 读的那份格式：`@` 给地址，之后每行一个字节。
    行内超过 2 个十六进制数字的按**大端**拆成多个字节（与 $readmemh 对"字"的处理一致）。
    """
    mem = {}
    addr = 0
    with open(path) as f:
        for lineno, line in enumerate(f, 1):
            line = line.split("//")[0].strip()
            if not line:
                continue
            if line.startswith("@"):
                try:
                    addr = int(line[1:].strip(), 16)
                except ValueError:
                    sys.exit("%s:%d: 坏的 @ 地址：%r" % (path, lineno, line))
                continue
            for tok in line.split():
                if len(tok) % 2:
                    tok = "0" + tok
                try:
                    bs = bytes.fromhex(tok)
                except ValueError:
                    sys.exit("%s:%d: 坏的十六进制：%r" % (path, lineno, tok))
                for b in bs:
                    mem[addr] = b
                    addr += 1
    if not mem:
        sys.exit("%s: 一个字节都没读到" % path)
    return mem


def image_bytes(mem, base=None, end=None):
    """把 {addr: byte} 压成连续的一段字节；空洞补 0（并报告）"""
    lo = min(mem) if base is None else base
    hi = max(mem) + 1 if end is None else end
    holes = [a for a in range(lo, hi) if a not in mem]
    if holes:
        print("    注意：镜像在 %d 个地址上有空洞，按 0 填（$readmemh 是保留原值，"
              "这里为了流式写只能填 0）" % len(holes))
    return lo, bytes(mem.get(a, 0) for a in range(lo, hi))


def assemble(as_src, out_hex):
    """现场汇编一份 .s（与 Makefile 里 board_hex 那一步等价）。

    ⚠ 和 boot/mkboot.sh、boot/mkexe.sh 一样，把 `devices/dbg-con/dbg_con.s`
      也**排在程序后面**链进来：这样用户 .s 里直接 `jal ra, r0, @dbg_putc`
      就能用调试控制台（P3.5）。不调用它只是多 36 字节。
      （排后面：复位向量硬连线到 0，入口必须是程序那一份。）
    """
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    asm = os.path.join(root, "tools/assembler/bin/myrisc32-none-abi-as")
    dbgcon = os.path.join(root, "devices/dbg-con/dbg_con.s")
    if not os.path.exists(asm):
        sys.exit("找不到汇编器 %s；程序必须能汇编才能下载" % asm)
    r = subprocess.run([asm, "-i", as_src, "-i", dbgcon, "-o", out_hex, "-f", "hex"],
                       capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit("汇编失败：\n%s%s" % (r.stdout, r.stderr))
    print("    汇编 %s -> %s" % (as_src, out_hex))
    return out_hex


def _toolchain(root):
    """C 工具链的四个部件（cproc / qbe / crt0 / 汇编器）"""
    cc = os.path.join(root, "tools/cproc-qbe-cc/cproc/cproc")
    qbe = os.path.join(root, "tools/cproc-qbe-cc/qbe-1.2/qbe")
    crt0 = os.path.join(root, "tools/cproc-qbe-cc/qbe-1.2/myrisc32/crt0.s")
    asm = os.path.join(root, "tools/assembler/bin/myrisc32-none-abi-as")
    for p in (cc, qbe, asm):
        if not os.path.exists(p):
            sys.exit("找不到 %s。\n先跑：make -C tools/cproc-qbe-cc/qbe-1.2 && make -C tools/assembler" % p)
    return cc, qbe, crt0, asm


def compile_c(c_src, out_hex):
    """把 .c 现场编译成字节级 hex：cproc -> qbe -> 汇编器

    与 test-instr/autotest/run_dma_c.sh、run_breath.sh 里那条链完全一样
    （同一份 crt0、同一个汇编器），所以"仿真里验过的程序"和"下载到板上的
    程序"是同一份源码、同一个产物格式。

    ⚠ crt0（设栈顶 + 跳 main）现在是**普通汇编输入**：跟着别的 .s 一起交给
      汇编器，而且**排第一** —— 复位向量硬连线到 0，段基址按命令行顺序分配。
      栈顶就是那个 .s 里的 `lui sp, 0x4`；换内存图就改它，不用动编译器。
    """
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    cc, qbe, crt0, asm = _toolchain(root)
    ssa = out_hex + ".ssa"
    as1 = out_hex + ".asm"

    # 第三个输入 dbg-con/dbg_con.s：C 程序 include 了 dbg_con.h 时 link 得到
    # dbg_putc（与 boot/mkboot.sh、boot/mkexe.sh 同一顺序：crt0、程序、辅助库）。
    dbgcon = os.path.join(root, "devices/dbg-con/dbg_con.s")
    for argv, what, e in (
            ([cc, "-emit-qbe", "-I", os.path.join(root, "stdlib"),
              c_src, "-o", ssa], "cproc", None),
            ([qbe, "-o", as1, ssa], "qbe", None),
            ([asm, "-i", crt0, "-i", as1, "-i", dbgcon,
              "-o", out_hex, "-f", "hex"], "汇编器", None)):
        r = subprocess.run(argv, capture_output=True, text=True, env=e)
        if r.returncode != 0:
            sys.exit("%s 失败（%s）：\n%s%s" % (what, " ".join(argv), r.stdout, r.stderr))
    print("    编译 %s -> %s（cproc -> qbe -> 汇编器）" % (c_src, out_hex))
    return out_hex


def build_program(src, out_hex):
    """按扩展名挑编译方式：.s 汇编 / .c 走 C 工具链 / .hex 直接当镜像用

    有 .c 这条路，才有"写一个 C 程序、下载、看现象"这种用法
    （例如 tops/dbg/prog/breath_dma.c 的 DMA 呼吸灯）——
    全程还是同一个比特流，没有重新综合。
    """
    ext = os.path.splitext(src)[1].lower()
    if ext == ".c":
        return compile_c(src, out_hex)
    if ext in (".hex", ".mem"):
        return src
    return assemble(src, out_hex)


# ---------------------------------------------------------------- 测试脚手架
class T:
    def __init__(self):
        self.n = 0
        self.bad = 0

    def ok(self, msg=u""):
        print(u"ok  [%d] %s" % (self.n, msg))
        self.n += 1

    def fail(self, msg):
        print(u"FAIL[%d] %s" % (self.n, msg))
        self.n += 1
        self.bad += 1

    def chk(self, cond, msg, failmsg):
        if cond:
            self.ok(msg)
        else:
            self.fail(failmsg)
        return cond


def st_name(s):
    return "----" if s is None else "%02x %s" % (s, ST_NAME.get(s, "?"))


# ---------------------------------------------------------------- 主流程
def main():
    ap = argparse.ArgumentParser(
        description="dbg 主机工具：链路 / 停机 / RAM 自检 + 分时换程序",
        formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", default="/dev/ttyUSB1", help="默认 /dev/ttyUSB1")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--prog", action="append", default=None,
                    help="要下载的程序，可重复。接受 .s（汇编）/ .c（走 C 工具链）"
                         "/ .hex（现成镜像）；默认 prog/blink_2x.s 和 prog/blink_half.s")
    ap.add_argument("--secs", type=float, default=5.0, help="每支程序跑多久，默认 5 秒")
    ap.add_argument("--no-run", action="store_true",
                    help="下载+校验+RESET 后立刻退出，不等程序跑。适合'程序自己会往"
                         "用户串口打输出'的场景：主机不用干等，看串口就行")
    ap.add_argument("--no-verify", action="store_true",
                    help="跳过**逐字节**回读比对（上万字节时它要几十秒，是迭代里最慢"
                         "的一段）。BURST_W 的 count/sum16 仍然会校验")
    ap.add_argument("--no-download", action="store_true", help="只验链路与 RAM，不下载程序")
    ap.add_argument("--dark", action="store_true",
                    help="追加判定测试：下载全 0 -> RESET -> LED 应停住不闪（跑完自动恢复）")
    ap.add_argument("--restore", action="store_true",
                    help="跑完把 tops/blinky/gpio_blink.s 装回去（否则停在最后一支）")
    ap.add_argument("--tries", type=int, default=10, help="单笔最多重传次数，默认 10")
    ap.add_argument("-v", "--verbose", action="store_true", help="打印每笔的原始字节")
    args = ap.parse_args()

    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    t = T()

    progs = args.prog or [os.path.join(root, "tops/dbg/prog/blink_2x.s"),
                          os.path.join(root, "tops/dbg/prog/blink_half.s")]
    for p in progs:
        if not os.path.exists(p):
            sys.exit("找不到 %s" % p)

    print("端口 %s @ %d baud（单笔最多重传 %d 次）" % (args.port, args.baud, args.tries))
    d = Dbg(args.port, args.baud, args.tries, args.verbose)
    d.drain(0.3)

    # ---- [1] 链路 ------------------------------------------------------------
    st, dat, n = d.ping()
    if not t.chk(st == ST_OK and dat == PING_MAGIC,
                 "PING -> data=%08x" % (dat or 0),
                 "PING 失败（status=%s data=%s）—— 依次查："
                 "① 板子跑的是不是 tops/dbg 的比特流（make just_run 下到 SRAM，"
                 "掉电或复位就没了）；② 调试器有没有停在 BL616 控制台"
                 "（本脚本开串口时会自检并自动切回）；③ 端口/波特率"
                 % (st_name(st), dat)):
        print("\n=== FAIL: 链路就不通，后面的不用测了 ===")
        return 1

    # ---- [2] 运行中不许碰总线 -------------------------------------------------
    st, _, _ = d.lb(0)
    t.chk(st == ST_NOT_HALT, "运行中 LB -> NOT_HALT（DM 的总线互斥生效）",
          "运行中 LB 竟然回了 %s；应该被 debug_stop 挡住" % st_name(st))
    st, _, _ = d.sb(0, 0xA5)
    t.chk(st == ST_NOT_HALT, "运行中 SB -> NOT_HALT",
          "运行中 SB 竟然回了 %s" % st_name(st))

    # ---- [3] HALT ------------------------------------------------------------
    st, _, _ = d.halt()
    t.chk(st == ST_OK, "HALT -> OK（此刻 LED 应该停住不闪了）",
          "HALT 回了 %s" % st_name(st))
    st, _, _ = d.lb(0)
    t.chk(st == ST_OK, "停机后 LB 可用（说明时钟真的被钳住了）",
          "HALT 之后 LB 还是 %s —— debug_stop 没生效" % st_name(st))

    # ---- [4] RAM 字节读写自检 -------------------------------------------------
    # 挑一个镜像之外的地址，先把原值存下来，测完还回去。
    #
    # ⚠ scratch 必须落在 [0, RAM_LIMIT) 内，而且 scratch+8（本函数用到的最大的
    #   偏移）也不能越界 —— 也就是 scratch <= 0xBFF7（RAM_LIMIT = 0xC000）。
    #   历史：原先写的是 0x8000，正好**等于**当时的 RAM_LIMIT（[0x0000, 0x7FFF]），
    #   被判 BAD_ADDR，和下面"越界 SB -> BAD_ADDR"那条自检互相矛盾，于是挪到
    #   0x7FF0。2026-10-17 data1-4 加深到 8K 后 0x7FF0 落在 **data2**（0x6000-0x7FFF）
    #   里，仍然有效；镜像只用到 0x0000 起步的几十字节，不冲突。
    scratch = 0x7FF0
    orig = []
    for a in range(scratch + 3, scratch + 8):
        st, dat, _ = d.lb(a)
        if st != ST_OK:
            t.fail("读 scratch 0x%04x 失败：%s" % (a, st_name(st)))
            break
        orig.append((a, dat & 0xFF))
    else:
        t.ok("scratch 0x%04x..0x%04x 原值已记录 %s"
             % (scratch + 3, scratch + 7, " ".join("%02x" % v for _, v in orig)))

        st, dat, _ = d.sb(scratch + 5, 0x77)
        st2, dat2, _ = d.lb(scratch + 5)
        t.chk(st == ST_OK and st2 == ST_OK and dat2 == 0x77,
              "SB/LB 0x%04x = 0x77" % (scratch + 5),
              "SB/LB 不对：SB status=%s 读回=%s" % (st_name(st), dat2))

        # byte_en 隔离：只该动被寻址的那一个字节（专抓"整字被写"）
        bad = []
        for a in (scratch + 3, scratch + 4, scratch + 6, scratch + 7):
            st, dat, _ = d.lb(a)
            if dat & 0xFF:
                bad.append("0x%04x=%02x" % (a, dat & 0xFF))
        t.chk(not bad, "byte_en 隔离：邻居字节没被写",
              "邻居被写坏了：%s（byte_en 或道选错了）" % " ".join(bad))

        # 不许别名：写两个不同地址要互不影响（专抓"按 addr[1:0] 选道"那种读写对称的错）
        d.sb(scratch + 6, 0xC3)
        d.sb(scratch + 8, 0xE5)
        _, v1, _ = d.lb(scratch + 6)
        _, v2, _ = d.lb(scratch + 8)
        t.chk((v1 & 0xFF) == 0xC3 and (v2 & 0xFF) == 0xE5,
              "不许别名：0x%04x=%02x 0x%04x=%02x" % (scratch + 6, v1 & 0xFF,
                                                     scratch + 8, v2 & 0xFF),
              "地址别名了：读回 %02x / %02x，期望 c3 / e5" % (v1 & 0xFF, v2 & 0xFF))

        # 越界地址必须报错：北桥对未译码地址是"静默成功"，得 DM 自己查
        st, _, _ = d.sb(RAM_LIMIT, 0x55)
        t.chk(st == ST_BAD_ADDR, "越界 SB 0x%08x -> BAD_ADDR" % RAM_LIMIT,
              "越界写回了 %s；DM 没查 RAM_LIMIT 就会变成静默丢数据" % st_name(st))

        for a, v in orig:                    # 还原
            d.sb(a, v)

    # ---- [5]~[8] 分时换程序：每支都下载一次，各跑 N 秒 -------------------------
    #   每支的序列：HALT -> BURST_W 流式下载 -> 逐字节回读校验 -> RESET -> 跑 N 秒。
    #   程序之间还会做一次逐字节 diff 打出来 —— blink_2x.s 与 gpio_blink.s 应该
    #   只差 2 个字节（偏移 10/30 的延时立即数），这就是"LED 节奏的变化只来自
    #   那一笔下载"的依据。
    if not args.no_download:
        prev = None
        for i, src in enumerate(progs):
            name = os.path.basename(src)
            print("\n    === [%d/%d] %s ===" % (i + 1, len(progs), name))

            st, _, _ = d.halt()          # 第一支前已经 halt 过，对第二支是必须的
            if st != ST_OK:
                t.fail("HALT 失败：%s" % st_name(st))
                return 1

            hex_path = build_program(src, "/tmp/dbg_host_%d.hex" % i)
            mem = load_hex(hex_path)
            base, img = image_bytes(mem)
            print("    镜像 %d 字节，地址 0x%08x..0x%08x"
                  % (len(img), base, base + len(img) - 1))
            if base != 0:
                print("    注意：镜像不从 0 开始，而 RESET 之后 CPU 是从 PC=0 取指的")

            # ---- [5] BURST_W ----
            cnt, bsum, n, st = d.burst_w(base, img)
            if not t.chk(st == ST_OK and cnt == len(img) and bsum == (sum(img) & 0xFFFF),
                         "BURST_W 下载 %s：%d 字节，count=%s sum16=%s（重传 %d 次）"
                         % (name, len(img), cnt,
                            "0x%04x" % bsum if bsum is not None else "----", n - 1),
                         "BURST_W 失败：status=%s count=%s sum16=%s，期望 count=%d sum16=0x%04x"
                         % (st_name(st), cnt, bsum, len(img), sum(img) & 0xFFFF)):
                print("\n=== FAIL：下载没成，下面不用比对了 ===")
                return 1

            # ---- [6] 逐字节回读比对 ----
            # ⚠ 这一步是**逐字节**走 lb，一字节一个来回；上万字节的镜像要几十秒，
            #   是日常迭代里最慢的一段。--no-verify 跳过它（BURST_W 的 count/sum16
            #   还在，足够挡住绝大多数下载错误）。
            if args.no_verify:
                print("    [6] --no-verify：跳过逐字节回读（BURST_W 的 count/sum16 仍已校验）")
            else:
                diff = []
                for k, v in enumerate(img):
                    st, dat, _ = d.lb(base + k)
                    if st != ST_OK or (dat & 0xFF) != v:
                        diff.append("0x%04x: 写 %02x 读 %s" % (base + k, v, dat))
                        if len(diff) >= 4:
                            break
                t.chk(not diff, "逐字节回读：%d 字节全等" % len(img),
                      "回读不一致（最多列 4 处）：\n        " + "\n        ".join(diff))

            if prev is not None:
                dd = [(k, prev[k] if k < len(prev) else None,
                       img[k] if k < len(img) else None)
                      for k in range(max(len(prev), len(img)))
                      if (prev[k] if k < len(prev) else None)
                      != (img[k] if k < len(img) else None)]
                print("        与上一份镜像的差异（%d 处）：%s"
                      % (len(dd), "; ".join(
                          "偏移 %d: %s -> %s"
                          % (o, "--" if a is None else "%02x" % a,
                             "--" if b is None else "%02x" % b) for o, a, b in dd[:6])))
            prev = img

            # ---- [7] RESET 让它跑起来 ----
            st, _, _ = d.reset()
            t.chk(st == ST_OK, "RESET -> OK（CPU 从 PC=0 开始跑 %s）" % name,
                  "RESET 回了 %s" % st_name(st))
            if i == 0:
                print("        >>> 请看板子：LED 应该比上电那支**快一倍**")
            else:
                print("        >>> 请看板子：LED 应该比刚才**慢一倍**")
            if args.no_run:
                # 不等了：CPU 已经放开在跑，输出靠用户串口看。
                # 跳过 [8]（那是 DM 的自检，跟被测程序无关）和下面的 sleep。
                print("        >>> --no-run：不等了。CPU 已经在跑，"
                      "输出看用户串口（CH340 / ttyUSB0 @115200）")
                break
            print("        >>> 跑 %.1f 秒（这期间主机不碰板子）..." % args.secs)
            time.sleep(args.secs)

            # ---- [8] 跑起来之后又该被挡住（对称于运行中的 [2]）----
            st, _, _ = d.lb(0)
            t.chk(st == ST_NOT_HALT, "跑起来之后 LB 又回 NOT_HALT（时钟真的放开了）",
                  "跑起来之后 LB 还是 %s —— 时钟没放开" % st_name(st))

        # ---- [9] --dark：全 0 判定测试 --------------------------------------
        if args.dark:
            print("\n=== 判定测试：往 RAM 写全 0，LED 应该停止闪烁 ===")
            d.halt()
            zeros = bytes(len(img))
            cnt, bsum, n, st = d.burst_w(base, zeros)
            if not t.chk(st == ST_OK and cnt == len(img),
                         "下载 %d 个 0x00，count=%s" % (len(img), cnt),
                         "下载全 0 失败：status=%s count=%s" % (st_name(st), cnt)):
                return 1
            d.reset()
            print("        >>> 全 0 指令是取指公操作，程序不再写 gpio —— "
                  "LED 应该**不再变化**（常亮或常灭都对，关键是别闪）")
            print("        >>> 留 3 秒给你看，然后自动把真镜像装回去")
            time.sleep(3.0)

            d.halt()
            cnt, bsum, n, st = d.burst_w(base, img)
            t.chk(st == ST_OK and cnt == len(img), "真镜像装回，count=%s" % cnt,
                  "恢复失败：status=%s" % st_name(st))
            d.reset()
            print("        >>> LED 应该又开始闪了")

        # ---- [10] --restore：把基线程序装回去 -------------------------------
        # 不加这个开关的话，跑完停在最后一支上（默认是慢的那支），
        # 过一会儿再看板子容易以为出问题了。
        if args.restore:
            print("\n=== --restore：把 gpio_blink 装回去 ===")
            base_src = os.path.join(root, "tops/blinky/gpio_blink.s")
            d.halt()
            assemble(base_src, "/tmp/dbg_host_restore.hex")
            _, bimg = image_bytes(load_hex("/tmp/dbg_host_restore.hex"))
            cnt, bsum, n, st = d.burst_w(0, bimg)
            t.chk(st == ST_OK and cnt == len(bimg), "gpio_blink 装回，count=%s" % cnt,
                  "恢复失败：status=%s" % st_name(st))
            d.reset()
            print("        >>> LED 回到上电那支的节奏")

    else:
        # --no-download：没动过程序，但 CPU 已经被 halt 了，把它放回去，
        # 否则板子会一直停着（LED 不闪），看起来像把板子弄坏了。
        st, _, _ = d.resume()
        t.chk(st == ST_OK, "RESUME -> OK（把 CPU 放回去继续跑原来的程序）",
              "RESUME 回了 %s" % st_name(st))

    # ---- 汇总 ----------------------------------------------------------------
    print()
    if t.bad == 0:
        print("=== PASS：%d 项全过（含重传 %d 次）===" % (t.n, d.n_retry))
        if d.n_retry:
            print("    重传是正常的：板载串口没有 CRC，偶发单字节错位靠整笔重发兜住。")
        if not args.no_download and not args.dark:
            print("    想拿到\"RAM 内容真的决定 CPU 在跑什么\"的直接证据，加 --dark 再跑一次：")
            print("      下载全 0 -> RESET -> LED 应停住不闪 -> 自动恢复成闪。")
        if not args.no_download and not args.restore:
            print("    板子现在停在最后一支程序上（%s）；加 --restore 可以装回 gpio_blink。"
                  % os.path.basename(progs[-1]))
    else:
        print("=== FAIL：%d/%d 项没过（含重传 %d 次）===" % (t.bad, t.n, d.n_retry))
    return 1 if t.bad else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("\n中断。板子可能停在 HALT，重新跑一次脚本或按按键复位即可。")
        sys.exit(130)
