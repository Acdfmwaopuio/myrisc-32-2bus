#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""myrisc32-none-abi-dbg.py -- 板上 DM 的交互式主机端调试终端（gdb 式单行 REPL）

    python3 tops/dbg/myrisc32-none-abi-dbg.py                 # 自动找串口
    python3 tops/dbg/myrisc32-none-abi-dbg.py --port /dev/ttyUSB1
    python3 tops/dbg/myrisc32-none-abi-dbg.py --script t.mrdb  # 非交互跑脚本
    echo 'ping' | python3 tops/dbg/myrisc32-none-abi-dbg.py    # stdin 不是 tty 时自动走脚本模式

它是什么、不是什么
------------------
它**不是** gdb 的替代品。板上的 DM（tops/dbg/dbg.v）一共只有七个操作：

        PING / LB / SB / HALT / RESUME / RESET / BURST_W

换成人话：一个带 CPU 运行控制的**字节级内存窥视孔 + 流式下载器**。
没有读寄存器、没有读 PC、没有单步、没有断点 —— 这是**协议层**就没有，
不是没接出来（要补得动 RTL，见 doc/debug-system-design.md 的 P1）。

所以本终端的定位是「下载 / 检查 / 戳内存 + 本地反汇编」。其中 `dis` 是
唯一能"看见程序在干什么"的手段：读不到 PC，但能读到指令内存，然后在
主机侧反汇编出来。

一个决定形态的事实：写快读慢
----------------------------
    BURST_W（流式写）  载荷一口气发完     ≈ 0.1 ms/字节
    LB（一次一字节读） 10+1+6 = 16 字节  ≈ 1.4 ms/字节   <- 差 15 倍

协议里**只有流式写、没有流式读**。所以：下载一个程序很快，把 RAM 读出来
很慢（64KB 要 100 秒以上）。波特率由比特流里的 dbg_reload 定死，不改 RTL
动不了。本终端的应对是**读缓存**（同一次会话里重复看同一片区域免费）和
**`dis`/`d m` 默认只读一小段**，另外 `save` 可以把一段 RAM 落盘，之后在
本机随便看。

复用而不是重造
--------------
帧编解码、整笔重传、BL616 控制台自愈、hex 解析、汇编调用全都在
`dbg_host.py` 里，本文件直接 import，**一行都不改 dbg_host.py**。

命令（与 tbs/debugger-v2/DESIGN.md 的 s/n/r/d/w/b 命名保持同一套肌肉记忆）
-------------------------------------------------------------------------
    help / h                    本帮助
    ping / p                    链路存活
    id                          能力位 + 版本 —— **判断板子上是哪版比特流**
    stat / st                   本地状态 + 停机原因：串口 / 停机态 / 缓存 / 重传
    一行可以写多条，用 `;` 隔开：`halt ; r`
    halt [sync]                 掐停 CPU（状态保留）。`halt sync` 停在指令边界
    cont / c [wait]             放开；**默认不等**，立刻回到提示符。
                                `c wait` 才等停机，并把原因 + PC 打出来
    reset / rs                  复位 CPU 并从 PC=0 跑起来（⚠ 不复位从机）
    dump mem ADDR [CNT] / d m   十六进制 + ASCII 转储（默认 64 字节；
                                RAM 带缓存，**MMIO 一律现读**；
                                大于 64 字节的连续 RAM 走**流式读**，快两个数量级）
    dis ADDR [CNT]              读指令内存并**本地反汇编**（默认 64 字节）
    load FILE / l               汇编/编译并流式下载（.s / .c / .hex）
    write mem ADDR VAL / w m    写**一个字节**（SB）。RAM 直接写；
                                **落进 MMIO 会先拦下来问一次**（**默认开**，
                                要关掉给命令行 `--no-mmio-confirm`）
    reg / r / d r [NAME [VAL]]  读全部或单个架构状态；给 VAL 就是**写**
                                （r0-r15 可写，PC 那一窗只读；写 r0 回 RDONLY）
    p $pc                       打印一个状态（同 reg NAME）
    stepi / si [N]              单步 N **条指令**（停在指令边界，总线干净）
    stepm / smi [N]             单步 N 个**微指令**（能配 `reg mpc` 看微地址）
    stepc / scy [N]             单步 N 个**时钟**（停点不自洽，只作超细观察）
    abort                       把正在跑的目标停下来（就是 Ctrl-C 那条路）
    break ADDR / b ADDR         下 PC 断点（槽 0；`bw`/`br` 下数据断点，槽 1/2）
    b list                      列出断点（空槽也明说）
    b del [N|all]               删槽 N（默认 0），或 `b del all` 全删
                                **不需要停机**，跑着也能删/加；删完 `c` 就自由跑
    jump ADDR / j ADDR          改 PC（同时把微码时序复位回取指公操作）
    runto ADDR                  临时断点 + 跑（step over 用）
    wd [N]                      运行看门狗：N 个时钟拍后自动停（0 = 关）
    con [on|off|status]         调试控制台（P3.5）：程序用 CSR 15 打的字符。
                                **默认开**：停在 (dbg) 提示符时就自动显示
                                （后台线程读，`con off` 关、`con on` 开）。
                                `con` 单独敲 = 阻塞模式：连续打印，Ctrl-C
                                只退出本模式、不停目标；`c wait` 期间也会刷
    x / ADDR [CNT]              同 `d m`（gdb 的习惯叫法）

几条硬边界（协议决定的，改不了）
--------------------------------
1. **碰总线的命令都必须先停机**，否则 DM 回 NOT_HALT。本终端会自动停机并
   打印 `[已自动停机]`，然后记住原状态，`c` 能放回去。
2. **内存和 MMIO 完全平等**：DM 挂在主机口 0（就是 CPU 那个口），所以能用什么
   由北桥的译码表当场决定，DM 自己不再拿一个地址上界去猜。
   - 能访问：`0x0000-0xBFFF`（block0 + data1-4，data1-4 各 8K）和 `0xFFFF_8000+` 里**已译码**的
     MMIO 槽（intr_ctrl / usart1 / gpio / dma_ctrl / bus_ctrl）
   - 拒绝（BAD_ADDR）：`0x0000_C000-0xFFFF_7FFF` 这个空洞、以及 MMIO 里没译码的槽
   - 归 DMA 独占的设备回 `OWN`（和"地址不存在"分开报，排查方向不同）
   ⚠ 所以现在**读写外设是有副作用的**：读 usart1 的 DATA 会把 RX FIFO 弹掉、
     写 intr_ctrl 的 `+0x10` 会触发中断、写 bus_ctrl 会改所有权。`d m` 不再是
     只读无害的操作 —— 打到 MMIO 上要自己当心。本终端会对 MMIO 范围给出提醒。
3. **RESET 只复位 CPU、不复位从机**（doc/debug-system-design.md §7.12）：
   换程序时 gpio_reg.odr / intr_ctrl 的挂起位都还是上一支程序的残留值。
"""

import argparse
import contextlib
import glob
import io
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time

_HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, _HERE)

# 复用 dbg_host.py 的传输层与编解码 —— 不重复实现，也不改它一行
from dbg_host import (Dbg, ST_OK, ST_NOT_HALT, ST_NAME, PING_MAGIC,   # noqa: E402
                      RAM_LIMIT, MMIO_BASE, load_hex, image_bytes, build_program,
                      ST_EVT, ST_RDONLY, R_NAME, R_NONE, R_BP_PC, R_WP_WRITE,
                      R_WP_READ, R_STEP_DONE, R_RUN_TMO, R_ABORT, R_HOST_HALT,
                      REG_IDX, BP_PC, BP_WR, BP_RD, G_CYCLE, G_MICRO, G_INST)

ROOT = os.path.dirname(os.path.dirname(_HERE))
AS = os.path.join(ROOT, "tools/assembler/bin/myrisc32-none-abi-as")

# LB 一个来回 16 字节 @115200 = 1.39ms；加上 USB 往返和 DM 处理，按 1.45ms 估
LB_SEC_PER_BYTE = 1.45e-3

HEXDUMP_DEFAULT = 64
DIS_DEFAULT = 64
# 逐字节回读校验的开销上限：超过这个字节数就只查 sum16（免费）并说明
VERIFY_FULL_MAX = 512

# 分支类指令（本地反汇编时给它们补上目标地址；汇编器的反汇编器只标了 jal）
BRANCHES = ("beq", "bneq", "bgt", "blt", "bge", "ble")

HISTORY = os.path.expanduser("~/.myrisc32-dbg-history")


class DbgError(Exception):
    """命令失败。交互模式打印后继续，脚本模式据此置退出码。"""


# ---------------------------------------------------------------- 小工具
def parse_num(s):
    """接受十进制 / 0x 十六进制 / 负数"""
    s = s.strip()
    try:
        neg = s.startswith("-")
        v = int(s[1:] if neg else s, 0)
        return -v if neg else v
    except ValueError:
        raise DbgError("不是合法的数：%r（支持 10 / 0x1F / -4）" % s)


def fmt_eta(n):
    """按 LB 速率给个耗时预估，免得用户以为卡死了"""
    s = n * LB_SEC_PER_BYTE
    return "%.1f 秒" % s if s < 60 else "%.1f 分钟" % (s / 60.0)


# ------------------------------------------------------------------ MMIO 提示
# ⚠ 这张表**只用于打印提醒**，**不参与任何"能不能访问"的判断** —— 判权自始至终
#   在北桥的译码表（DM 回 BAD_ADDR / OWN）。所以它跟 RTL 漂移的最坏后果是"提示
#   写得不准"，不会造成功能错误。正因为如此才敢在这里放一份：没有它，"确认要写
#   吗"只是一句空话，用户根本不知道自己在写什么。
#   刻意写得粗（只到"设备 + 需要注意的那个寄存器"），不逐位解释 —— 越细越容易漂。
MMIO_SLOTS = [
    (0xFFFF_F000, 0xFFFF_F3FF, "intr_ctrl 中断控制器",
     "写 +0x10 会**软件触发中断**；+0x0C 写 1 清挂起位"),
    (0xFFFF_F400, 0xFFFF_F7FF, "usart1 片上串口",
     "读 +0x00 DATA 会**弹掉 RX FIFO**；写 +0x00 是发一个字节"),
    (0xFFFF_F800, 0xFFFF_FBFF, "gpio（+0x00 ODR 写 / +0x04 IDR 读）",
     "写 ODR 会**直接改板载 4 颗 LED**（低电平点亮）和 gpio[7:0] 引脚"),
    (0xFFFF_FC00, 0xFFFF_FC1F, "dma_ctrl DMA 引擎",
     "写 +0x0C CTL 会启动/中止搬运"),
    (0xFFFF_FC20, 0xFFFF_FC3F, "bus_ctrl_reg 所有权 / 违规记录",
     "写 +0x00 OWN 会**改设备归谁**；+0x04 写 bit15 清违规记录"),
]


def mmio_desc(addr):
    for lo, hi, name, note in MMIO_SLOTS:
        if lo <= addr <= hi:
            return "%s —— 注意：%s" % (name, note)
    return "**没有译码**的 MMIO 地址（会回 BAD_ADDR；具体由北桥判）"


# ---------------------------------------------------------------- 目标
class OfflineDbg:
    """没有板子时的替身（--no-connect）：让 REPL / Tab 补全 / help 能跑起来。

    只为"界面与命令解析"服务。**所有碰总线的操作一律报错，绝不假装成功** ——
    假装成功会让无板测试给出假信心（这条和"离线 UI 测试"是同一件事的两面）。
    """

    baud = 0
    n_retry = 0

    def _offline(self, *a, **k):
        raise DbgError("离线模式（--no-connect）：这里没有板子，这条命令不执行")

    # ⚠ 每加一个 Dbg 的方法都要记得加到这里 —— 漏了的话离线敲那条命令会
    #   AttributeError，而不是规规矩矩地说"这里是离线模式"。
    ping = halt = resume = reset = lb = sb = burst_w = cmd = _offline
    id = stat = rreg = wreg = setpc = step = runto = abort = dmcfg = _offline
    bp_set = bp_clr = bp_ctl = bp_addr = burst_r = regdump = _offline
    read_all_regs = read_frame = con_read = _offline

    def drain(self, t=0.05):
        pass


class Target:
    """一个连着 DM 的板子。

    职责：维持"现在到底停没停"这个状态、给读加缓存、在协议要求时自动停机。
    ⚠ 这里的 halted 只是**我们最后一次操作的结果**，不是实时的：
      你按了板上复位键，本进程是不知道的。`stat` 会用 LB(0) 重新探一次。
    """

    def __init__(self, d, port, out=print, mmio_confirm=True):
        self.d = d
        self.port = port
        self.out = out
        # 写 MMIO 前的确认开关。**默认开**（True）—— 写外设的副作用和写 RAM
        # 不是一个量级，所以默认要人点头，关掉得显式给 --no-mmio-confirm。
        self.mmio_confirm = mmio_confirm
        self.cache = {}          # addr -> byte，纯读缓存
        self.con_dropped = 0     # 控制台累计丢弃计数（用来只在变化时提示一次）
        self.halted = None       # None=未知 / True / False
        self.auto_halted = False  # 本次停机是不是我们自动做的
        self._mmio_warned = False  # MMIO 副作用的提醒只打一次
        # ── 调试控制台（P3.5）：停在 (dbg) 提示符时**默认**就把程序打的字符显示出来
        #    `con off` 关、`con on` 开；`con` 单独敲仍是原来的阻塞式查看。
        self.con_auto = True
        self.con_prompt = "(dbg) "   # run_repl 换成实际的提示符
        # 串口是**一条共享链路**：后台控制台线程的每笔 0x04 CON 不能和主线程的
        # 命令帧交错（BURST_W 是"请求+载荷一口气写"，插进去就废了）。这把锁把
        # "一笔完整事务"框住：线程只拿它做一次 CON 查询，主线程拿它跑整条命令
        # —— 长命令（`c wait` / 阻塞式 `con`）期间线程自然让路，那两种场合本来
        # 就由命令自己刷控制台。
        self.io_lock = threading.RLock()

    # ------------------------------------------------------------ 状态
    def probe_halt(self):
        """用 LB(0) 探活，不改任何状态。

        CPU 跑着时 DM 回 NOT_HALT，停着时回 OK —— 这正好是个真状态探针，
        比纯记账可靠（不依赖本进程记没记对）。
        """
        st, _, _ = self.d.lb(0)
        if st == ST_OK:
            self.halted = True
        elif st == ST_NOT_HALT:
            self.halted = False
        else:
            self.halted = None
        return self.halted

    def _mmio_warn(self, addr, n):
        """这段地址碰不碰 MMIO？碰过就只提醒一次，免得刷屏。

        提醒而不是拦截：拦截等于在主机侧再写一份内存图，会跟 RTL 漂移。
        真正"能不能"由北桥说了算（BAD_ADDR / OWN）。
        """
        if addr + n <= MMIO_BASE:
            return False
        if self._mmio_warned:
            return False
        self._mmio_warned = True
        return True

    def ensure_halt(self):
        """协议规定碰总线前必须先停机；没停就自动停，并明说。"""
        if self.halted is None:
            self.probe_halt()
        if self.halted:
            return
        st, _, _ = self.d.halt()
        if st != ST_OK:
            raise DbgError("HALT 失败：%s" % ST_NAME.get(st, st))
        self.halted = True
        self.auto_halted = True
        self.out("[已自动停机]（协议要求碰总线前必须先停；`c` 放回去）")

    def invalidate(self):
        """清空读缓存。

        `load`/`reset` 之后必须清 —— 否则"逐字节回读校验"会读到自己缓存里的
        旧值，等于没校验。整体清空足够便宜（就是个 dict.clear），而且语义最不容易错。
        """
        self.cache.clear()

    # ------------------------------------------------- 调试控制台（P3.5）
    def _emit_bytes(self, b):
        """把控制台字节原样写到 stdout。

        ⚠ 不按行解析、也不做 UTF-8 解码：程序可能打中文（UTF-8 多字节），
          按字符解码会被每次取到的一个字节切断。原样透传最省心。
        """
        buf = getattr(sys.stdout, "buffer", None)
        if buf is not None:
            buf.write(b)
            buf.flush()
        else:
            sys.stdout.write(b.decode("latin-1"))
            sys.stdout.flush()

    def _con_collect(self, max_chars=64):
        """把目标已产生的控制台字符**读出来**（不打印），返回 (bytes, ok)。

        每读一个字符一笔 0x04 CON（约 1.4ms + USB 往返）。坏帧只丢这一个字符、
        **绝不重发**（con_read 是协议里唯一的非幂等命令）。"""
        out = bytearray()
        while len(out) < max_chars:
            st, pend, ch, drop = self.d.con_read()
            if st is None:
                return bytes(out), False
            if drop != self.con_dropped:
                self.con_dropped = drop
                self.out("\n[控制台] 没人在看时丢了 %d 个字符" % drop)
            if not pend:
                break
            out.append(ch)
        return bytes(out), True

    def pump_console(self, max_chars=64):
        """把目标已经产生的控制台字符打出来，返回这次打印的字符数。

        用在 `con` / `c wait` 这些"明确在看着目标"的循环里；停在提示符时的
        自动显示走后台线程（见 console_auto_loop），两者共用 _con_collect。
        """
        b, _ = self._con_collect(max_chars)
        if b:
            self._emit_bytes(b)
        return len(b)

    def _con_render(self, data):
        """打印自动控制台的一批字节，且**不弄乱 (dbg) 提示符行**。

        打印时用户可能正停在提示符上（readline 已经画好了 prompt，甚至敲了
        半行）。所以：清掉当前行 → 输出 → 保证以换行收尾 → 把 prompt 和已敲
        的缓冲原样画回去。readline 下一次按键会自己重画整行，所以不会累积。
        """
        buf = ""
        try:
            import readline
            buf = readline.get_line_buffer()
        except Exception:
            pass
        o = sys.stdout
        o.write("\r\x1b[K")
        o.flush()
        self._emit_bytes(data)
        if not data.endswith(b"\n"):
            o.write("\n")
        o.write(self.con_prompt + buf)
        o.flush()

    def console_auto_loop(self, stop):
        """后台线程：停在提示符时持续显示控制台（`con off` 随时能关）。

        ⚠ 只在**没有命令在跑**的时候读（靠 io_lock）；连续坏帧/串口没了会自动
          关掉自己，别让一个后台线程把整个会话拖成 0.5s 一卡。

        ⚠ 按**行**输出，不按"每次读到的批次"输出：程序可能只是一个个字符地
          连打、很久没有换行（比如 `for(;;) dbg_putc('x');`）。要是每批 32 个
          就强行补一个换行，屏幕上会变成 32 个字符一行的碎条。所以这里攒着：
          见到行尾（`\r` / `\n`，成对的 CRLF/LFCR 算一个）才打；没有换行的
          残行等 100ms 没有新字节再冲出去。
        """
        errs = 0
        pending = b""
        last_rx = 0.0
        while not stop.is_set():
            if not self.con_auto:
                pending = b""      # `con off`：没显示出来的就别再翻旧账
                stop.wait(0.05)
                continue
            with self.io_lock:
                if stop.is_set() or not self.con_auto:
                    continue
                try:
                    data, ok = self._con_collect(32)
                except Exception:
                    data, ok = b"", False
                if not ok:
                    errs += 1
                    if errs >= 3:
                        self.con_auto = False
                        self.out("\n[控制台] 连续 3 次读不到，自动显示已关闭"
                                 "（`con on` 可重开）")
                else:
                    errs = 0
            if data:
                pending += data
                last_rx = time.time()
                # 行尾 `\r` / `\n` 都算，而且**成对的 CRLF / LFCR 要一起吃掉**。
                #   只看 `\n` 会出事：程序若按 `"\n\r"`（先 LF 后 CR）发，
                #   拆走 `\n` 后剩一个孤零零的 `\r`，100ms 后当成残行补一个换行
                #   —— 屏幕上就多一个空行（实测踩到）。
                while pending:
                    pos = -1
                    for ch in (b"\r", b"\n"):
                        p = pending.find(ch)
                        if p >= 0 and (pos < 0 or p < pos):
                            pos = p
                    if pos < 0:
                        break
                    line = pending[:pos]
                    term = pending[pos:pos + 1]
                    pending = pending[pos + 1:]
                    if pending[:1] in (b"\r", b"\n") and pending[:1] != term:
                        pending = pending[1:]
                    self._con_render(line + b"\n")
            # 残行（程序还没打换行）：等 100ms 静默，或者攒够一行宽（79 字节）
            # 就冲出去。只等静默是不够的 —— 程序持续连打时永远等不到静默。
            if pending and (len(pending) >= 79 or time.time() - last_rx > 0.10):
                self._con_render(pending + b"\n")
                pending = b""
            if not data:
                stop.wait(0.01)

    # ------------------------------------------------------------ 读写
    def read(self, addr, n, progress=True):
        """逐字节 LB 读。RAM 走缓存，**MMIO 一律现读**（这里是全部慢的来源）。"""
        if addr < 0 or addr + n > 0x1_0000_0000:
            raise DbgError("地址超出 32 位空间：0x%X..0x%X" % (addr, addr + n - 1))
        # ⚠ 不再自己判"越界"：能不能访问由北桥的译码表当场决定，DM 会回
        #   BAD_ADDR / OWN。主机侧再拦一道就等于复制了那份内存图（会漂移）。
        #   但 MMIO 有副作用，所以要提醒 —— 这是"信息"不是"许可"。
        if self._mmio_warn(addr, n):
            self.out("⚠ 这段落在 MMIO（>= 0x%08X）：读写外设**可能有副作用**，"
                     "比如读 usart1 DATA 会弹掉 RX FIFO、写 intr_ctrl +0x10 会触发中断。"
                     % MMIO_BASE)
        self.ensure_halt()

        # MMIO **不进缓存、也不从缓存取**。两个理由：
        #   1) 同一个寄存器在它的**字节偏移上是别名**的 —— 读 0xFFFF_F801 和读
        #      0xFFFF_F800 拿到的是同一个 8 位 ODR。所以"写一个字节只失效那一个
        #      地址"根本不够，别的偏移会留旧值。
        #      （实测踩过：写 ODR=0 之后 `d m 0xFFFF_F800 4` 回 `00 0f 0f 0f`，
        #        后三个 0f 就是上一条 d m 的残留；新进程里同一读是 00 00 00 00。）
        #   2) 更根本的是 MMIO **本来就不可重复读**：状态位自己会变（uart 的
        #      rx_req、IDR 反映引脚电平、中断挂起位），有些读还有副作用
        #      （uart DATA 会弹 RX FIFO）。缓存等于把一份陈旧快照当现状给用户。
        # RAM 照旧缓存 —— 那才是真正可重复读的。
        def cacheable(a):
            return a < MMIO_BASE

        todo = [a for a in range(addr, addr + n)
                if (not cacheable(a)) or a not in self.cache]

        # 快路：整段都在 RAM 里、缺口又够大时，一条流式读拿回来。
        #   ⚠ 只对**内存**开这条路。MMIO 不可重复读、还有副作用，绝不能被流式抓走
        #     （`cacheable()` 已经把 MMIO 排除了，这里再加一条上界判断做双保险）。
        #   实测意义很大：16K 镜像的逐字节回读从 ~24s 降到 ~1s。
        if n >= 64 and addr + n <= MMIO_BASE and len(todo) >= 64:
            if progress:
                self.out("  流式读 %d 字节…" % n)
            st, payload = self.d.burst_r(addr, n)
            if st == ST_OK and len(payload) == n:
                for i, b in enumerate(payload):
                    self.cache[addr + i] = b
                todo = [a for a in todo if a not in self.cache]
            else:
                self.out("  （流式读失败：%s；退回逐字节，会慢一些）"
                         % ST_NAME.get(st, st))
        if todo and progress and n > 256:
            self.out("  读取 %d 字节（其中 %d 字节要走串口，约 %s）…"
                     % (n, len(todo), fmt_eta(len(todo))))

        buf = bytearray(n)
        done = 0
        for i in range(n):
            a = addr + i
            v = self.cache.get(a) if cacheable(a) else None
            if v is None:
                st, dat, _ = self.d.lb(a)
                if st != ST_OK:
                    raise DbgError("读 0x%04X 失败：%s" % (a, ST_NAME.get(st, st)))
                v = dat & 0xFF
                if cacheable(a):
                    self.cache[a] = v
                done += 1
                if progress and n > 256 and done % 256 == 0 and sys.stdout.isatty():
                    self.out("    … %d/%d" % (done, len(todo)))
            buf[i] = v
        return bytes(buf)

    def write_byte(self, addr, val):
        """写一个字节（SB）。

        ⚠ 和读不一样，**写外设是会真的改东西的** —— 可能触发中断、改所有权、
          把 LED 点亮。所以落进 MMIO 时要单独确认一次，而不是无脑写下去。
          RAM 不确认（那是下载程序的地盘，写错大不了重下）。

        **默认就是确认（`mmio_confirm=True`）**，要关掉得显式给
        `--no-mmio-confirm`（别名 `--yes` / `-y`）。

        要不要确认只看 `self.mmio_confirm` —— **不要再加一个同名参数**：
        曾经加过 `assume_yes=False`，而调用方没传，于是 --yes 静默失效。
        """
        if addr < 0 or addr > 0xFFFF_FFFF:
            raise DbgError("地址超出 32 位空间：0x%X" % addr)
        # 能不能访问不自己判（交给北桥，理由同 read()）；但副作用必须确认
        if addr >= MMIO_BASE:
            self.out("⚠ 0x%08X 是 MMIO：%s" % (addr, mmio_desc(addr)))
            if self.mmio_confirm:
                if not sys.stdin.isatty():
                    raise DbgError(
                        "拒绝在非交互模式下写 MMIO（确认默认开启）。"
                        "确认无误就加 --no-mmio-confirm 重跑，"
                        "或者把这一句写进脚本时自己承担后果")
                ans = input("    真的写吗？（写 yes 继续）").strip().lower()
                if ans not in ("yes", "y"):
                    self.out("已取消，没有写。")
                    return
        self.ensure_halt()
        st, _, _ = self.d.sb(addr, val & 0xFF)
        if st != ST_OK:
            raise DbgError("写 0x%04X 失败：%s" % (addr, ST_NAME.get(st, st)))
        self.cache.pop(addr, None)     # 缓存里的旧值立刻失效
        self.out("0x%08X <- 0x%02X" % (addr, val & 0xFF))

    # ------------------------------------------------------------ 命令
    def cmd_ping(self, args):
        self._no_args(args, "")
        st, dat, n = self.d.ping()
        if st != ST_OK or dat != PING_MAGIC:
            raise DbgError("PING 失败：status=%s data=%08x"
                           % (ST_NAME.get(st, st), dat or 0))
        self.out("链路 OK：PING -> %08x（%s，重传 %d 次）"
                 % (dat, self.port, n - 1))

    def cmd_stat(self, args):
        h = self.probe_halt()
        run = {True: "HALTED（已停机）", False: "RUNNING（跑着）",
               None: "未知（探活失败）"}[h]
        self.out("串口      : %s @ %d baud" % (self.port, self.d.baud))
        self.out("CPU       : %s" % run)
        st, s2, _ = self.d.stat()
        if st == ST_OK and s2 is not None:
            self.out("停机原因  : %s%s%s"
                     % (R_NAME.get(s2["stop_reason"], s2["stop_reason"]),
                        "  槽 %s" % ",".join(
                            str(i) for i in range(4)
                            if (s2["bp_hit_mask"] >> i) & 1)
                        if s2["bp_hit_mask"] else "",
                        "" if s2["at_boundary"] else "  （停点不在指令边界）"))
            if s2["watchdog"]:
                self.out("运行看门狗: 开")
        self.out("读缓存    : %d 字节" % len(self.cache))
        self.out("重传计数  : %d 次（板载串口无 CRC，整笔重发是正常兜底）"
                 % self.d.n_retry)
        if self.auto_halted:
            self.out("          （当前停机是本终端自动做的，`c` 可放回去）")

    def cmd_halt(self, args):
        """`halt` 异步停（可能停在总线忙的微步上）；`halt sync` 停在指令边界。

        差别是实打实的：异步停机抓"卡在等总线"的现场时有用，但停点**不可复现**；
        同步停机跑到下一个 `mpc==4`（取指公操作最后一行，那一拍总线是闲的），
        于是 PC/mpc 每次都一样，`reg pc` 才有意义。
        """
        sync = bool(args) and args[0] in ("sync", "s")
        if args and not sync:
            raise DbgError("halt 只接受 `sync`（或不带参数）。多的：%s" % " ".join(args))
        st, _, _ = self.d.halt(sync=sync)
        if st != ST_OK:
            raise DbgError("HALT 失败：%s" % ST_NAME.get(st, st))
        self.halted = True
        self.auto_halted = False
        self.out("已停机（%s；状态保留，`c` 原地继续）"
                 % ("同步：停在指令边界" if sync else "异步"))

    def cmd_cont(self, args):
        """放开 CPU。**默认立刻回到提示符**，`c wait` 才等它停下。

        为什么默认不等：交互里"放开"和"等它停"是两件事。默认等的话，
        断点没命中（或程序是个死循环）时提示符就卡在那儿，看着像工具挂了，
        还得 Ctrl-C。默认不等 + `stat` 随时能看状态，两个需求都不丢。
        （`runto` 是例外：它语义上就是"跑到某处"，所以固定等。）
        """
        wait = bool(args) and args[0] in ("wait", "w")
        if args and not wait:
            raise DbgError("cont 只接受 `wait`（或不带参数）。多的：%s" % " ".join(args))
        st, _, _ = self.d.resume()
        if st != ST_OK:
            raise DbgError("RESUME 失败：%s" % ST_NAME.get(st, st))
        self.halted = False
        self.auto_halted = False
        if not wait:
            self.out("已放开时钟，CPU 从当前位置继续（不等；"
                     "要看它停在哪用 `c wait` 或回头敲 `stat`）")
            return
        self.out("继续运行…（Ctrl-C 停下来）")
        self._wait_stop()

    def cmd_reset(self, args):
        self._no_args(args, "")
        st, _, _ = self.d.reset()
        if st != ST_OK:
            raise DbgError("RESET 失败：%s" % ST_NAME.get(st, st))
        self.halted = False          # RESET 会放开时钟、从 PC=0 开跑
        self.auto_halted = False
        self.invalidate()            # 从机不复位但 CPU 会重写 RAM，缓存不再可信
        self.out("已复位并从 PC=0 开始跑")
        self.out("⚠ RESET 只复位 CPU、不复位从机：gpio_reg.odr / 中断挂起位都还是"
                 "上一支程序留下的值（doc/debug-system-design.md §7.12）")

    def cmd_dump(self, args):
        if not args:
            raise DbgError("用法：dump mem ADDR [CNT]")
        addr = parse_num(args[0])
        cnt = parse_num(args[1]) if len(args) > 1 else HEXDUMP_DEFAULT
        if cnt <= 0:
            raise DbgError("CNT 要 > 0")
        if cnt > 256:
            self.out("（%d 字节要 %s；只有没缓存过的字节才会真的走串口）"
                     % (cnt, fmt_eta(cnt)))
        data = self.read(addr, cnt)

        for off in range(0, cnt, 16):
            row = data[off:off + 16]
            hexs = " ".join("%02x" % b for b in row)
            # 中间空一格，8 字节一切，方便肉眼对位
            if len(row) > 8:
                hexs = hexs[:23] + "  " + hexs[23:]
            asc = "".join(chr(b) if 32 <= b < 127 else "." for b in row)
            self.out("%08x  %-49s  |%s|" % (addr + off, hexs, asc))

    def cmd_wmem(self, args):
        """write mem ADDR VAL —— 写一个字节（SB）。

        只支持一个字节：协议里的 SB 就是一次一字节，不假装能做多字节写。
        要成片写用 `load`（它走 BURST_W 流式，快得多）。
        """
        if len(args) < 2:
            raise DbgError("用法：write mem ADDR VAL（ADDR/VAL 支持 10 / 0x1F；"
                           "一次写一个字节）")
        addr = parse_num(args[0])
        val = parse_num(args[1])
        if not 0 <= val <= 0xFF:
            raise DbgError("VAL 要落在 0x00..0xFF（SB 一次一个字节），给的是 0x%X" % val)
        self.write_byte(addr, val)

    def cmd_dis(self, args):
        if not args:
            raise DbgError("用法：dis ADDR [CNT]")
        addr = parse_num(args[0])
        cnt = parse_num(args[1]) if len(args) > 1 else DIS_DEFAULT
        if cnt <= 0:
            raise DbgError("CNT 要 > 0")
        if cnt % 4:
            cnt = (cnt + 3) & ~3
            self.out("（指令固定 4 字节，CNT 已对齐到 %d）" % cnt)
        data = self.read(addr, cnt)

        # 清掉上一条 dis 留下的基址，免得万一有指令没带 `// @addr` 时
        # 拿旧地址去换算分支目标（反汇编器目前每条都带，但别指望这个）
        Target._cur_addr = None

        # 喂给汇编器的反汇编器：写成它自己的 byte-level hex 格式（@addr + 每行一字节）
        fd, hexpath = tempfile.mkstemp(suffix=".hex", prefix="mrdb_dis_")
        try:
            with os.fdopen(fd, "w") as f:
                f.write("@%08X\n" % addr)
                for b in data:
                    f.write("%02X\n" % b)
            if not os.path.exists(AS):
                raise DbgError("找不到反汇编器 %s（先 make -C tools/assembler）" % AS)
            r = subprocess.run([AS, "-d", hexpath, "--no-abi"],
                               capture_output=True, text=True)
            if r.returncode != 0:
                raise DbgError("反汇编失败：\n%s%s" % (r.stdout, r.stderr))
            text = r.stdout
        finally:
            try:
                os.unlink(hexpath)
            except OSError:
                pass

        self.out("反汇编 0x%04X..0x%04X（从板上 RAM 读回，不是本地镜像）："
                 % (addr, addr + cnt - 1))
        for line in text.splitlines():
            # 去掉反汇编器自己的标题和末尾统计，本终端自己给头
            if line.startswith("// Disassembly of") or re.match(r"^//\s*\d+\s*条指令", line):
                continue
            self.out(self._annotate_branch(line))

    @staticmethod
    def _annotate_branch(line):
        """把控制流目标统一标注成 `\\t// -> @XXXXXXXX`。

        汇编器的反汇编器**只标了 jal**（`jal r0, r0, -40  // -> @000C`），
        分支只给原始偏移（`bneq r2, r0, -16`）—— 不换算就基本没法读。
        偏移是相对**本条指令自身地址**的（实测 led_flow：0x28 处 bneq -16 -> 0x18，
        0x30 处 beq +8 -> 0x38），所以从上一行的 `// @addr` 取基址。
        顺便把 jal 那行也规整成同样宽度，免得一条清单里两种格式。
        """
        # 地址标记行：记下来当基址，本身原样输出
        m = re.match(r"^\s*//\s*@([0-9A-Fa-f]{8})\s*$", line)
        if m:
            Target._cur_addr = int(m.group(1), 16)
            return line

        # 反汇编器自己标好的 jal 目标：只规整格式
        m = re.match(r"^(.*?)\s*//\s*->\s*@([0-9A-Fa-f]+)\s*$", line)
        if m:
            return "%s\t// -> @%08X" % (m.group(1), int(m.group(2), 16))

        # 分支：本地换算绝对地址
        m = re.match(r"^(\s*(?:%s)\s+\S+,\s*\S+,\s*)(-?\d+)\s*$"
                     % "|".join(BRANCHES), line)
        if m:
            base = Target._cur_addr
            if base is not None:
                return "%s\t// -> @%08X" % (line.rstrip(), base + int(m.group(2)))
        return line

    _cur_addr = None

    def cmd_load(self, args):
        if not args:
            raise DbgError("用法：load FILE（.s 汇编 / .c 走 C 工具链 / .hex 现成镜像）")
        src = args[0]
        if not os.path.exists(src):
            raise DbgError("找不到 %s" % src)

        # ⚠ 用**唯一**临时路径，并且**必须取 build_program 的返回值**。
        #
        #   build_program() 对 .hex/.mem 输入是"原样当镜像用"——直接 return src，
        #   **不会往 out_hex 里写任何东西**。（dbg_host.py 自己是
        #   `hex_path = build_program(src, out)` 再用返回值的，它没这个问题。）
        #
        #   忽略返回值就会去读一个固定路径的旧文件，现象极其难查：
        #   下载"成功"、count 和 sum16 全对上、逐字节回读也全等 —— 因为板上下载的
        #   和拿来比对的基准都是那份陈旧镜像。校验链路完好，错的是"要下载什么"。
        #   实测踩过：`l build/gpio_blink.hex`（44 字节 / sum16 0x0C21）实际下载了
        #   上一次 load 留下的 led_flow（64 字节 / sum16 0x0F42）。
        fd, hexpath = tempfile.mkstemp(suffix=".hex", prefix="mrdb_load_")
        os.close(fd)
        try:
            built = build_program(src, hexpath)
            if built != hexpath:
                # .hex/.mem 这条路：把**真正读的**文件打出来，免得再被同一类问题骗过去
                self.out("（.hex/.mem 直接当镜像：读的是 %s）" % built)
            mem = load_hex(built)
        finally:
            try:
                os.unlink(hexpath)
            except OSError:
                pass
        base, img = image_bytes(mem)
        self.out("镜像 %d 字节，地址 0x%08X..0x%08X"
                 % (len(img), base, base + len(img) - 1))
        if base != 0:
            self.out("⚠ 镜像不从 0 开始，而 RESET 之后 CPU 是从 PC=0 取指的")
        if base + len(img) > RAM_LIMIT:
            # 这一条**不**跟着"内存与 IO 平等"一起放开：程序镜像按定义就得落在
            # RAM 里，下载到外设寄存器上没有意义而且有害。
            raise DbgError("程序镜像超出 RAM 窗口（0x%08X..0x%08X > 0x%04X）—— "
                           "镜像必须落在 RAM 里；MMIO 虽然现在可读写，但不是放程序的地方"
                           % (base, base + len(img) - 1, RAM_LIMIT))

        self.ensure_halt()
        cnt, bsum, n, st = self.d.burst_w(base, img)
        want_sum = sum(img) & 0xFFFF
        if st != ST_OK or cnt != len(img) or bsum != want_sum:
            raise DbgError("BURST_W 失败：status=%s count=%s sum16=%s，期望 count=%d sum16=0x%04X"
                           % (ST_NAME.get(st, st), cnt, bsum, len(img), want_sum))
        self.invalidate()
        self.out("流式下载 OK：%d 字节，count=%d sum16=0x%04X（重传 %d 次）"
                 % (len(img), cnt, bsum, n - 1))

        # DM 的 sum16 只证明"串口收到的字节对"，不证明"真的落进 RAM 了"。
        # 再逐字节回读一遍才是实证，但要按 1.4ms/字节付费，所以小镜像才做。
        if len(img) <= VERIFY_FULL_MAX:
            bad = []
            for k, v in enumerate(img):
                st2, dat, _ = self.d.lb(base + k)
                if st2 != ST_OK or (dat & 0xFF) != v:
                    bad.append("0x%04X: 写 %02X 读 %s" % (base + k, v, dat))
                    if len(bad) >= 4:
                        break
            if bad:
                raise DbgError("逐字节回读不一致（最多列 4 处）：\n        "
                               + "\n        ".join(bad))
            self.out("逐字节回读 OK：%d 字节全等" % len(img))
        else:
            self.out("（%d 字节 > %d，跳过逐字节回读；sum16 已对上。"
                     "要强校验请改用小镜像或自行 dump 比对）"
                     % (len(img), VERIFY_FULL_MAX))

        self.out("CPU 仍停机。`rs` 从头跑，或 `c` 原地继续。")
        st, pc, _ = self.d.rreg(REG_IDX["cur_pc"])
        if st == ST_OK:
            self.out("（PC = 0x%08X；想看全部状态敲 `r`）" % pc)

    @staticmethod
    def _no_args(args, usage):
        """不接受参数的命令：多给了就报错。

        ⚠ 这条是踩出来的：`halt ; r` 在 `;` 还不是分隔符的时候，`;` 和 `r`
        被当成 `halt` 的多余参数**静默丢掉** —— 用户以为 `r` 执行了，其实没有，
        而且屏幕上只有 `halt` 的输出，看上去一切正常。宁可报错。
        """
        if args:
            raise DbgError("这条命令不接受参数（多的：%s）。%s"
                           % (" ".join(args), usage))

    # ---- P3 新增命令 ----
    def cmd_id(self, args):
        """ID：能力位 + 版本。

        **这是判断"板子上到底是哪一版比特流"的唯一可靠办法** —— ping 在两版
        上都通，`stat` 在旧固件上会静默退化成"只有本地信息"。
        """
        self._no_args(args, "")
        st, info, n = self.d.id()
        if st != ST_OK or not info:
            if st is None:
                raise DbgError(
                    "ID 没有任何响应 —— 多半是**板子上还是 P2 那版比特流**：\n"
                    "  旧固件的帧首重同步不认识 0x01，会把这个字节当噪声吃掉，\n"
                    "  所以既不回 BAD_OP 也不回任何东西。请重新综合并下载（tops/dbg）。")
            raise DbgError("ID 失败：status=%s" % ST_NAME.get(st, st))
        caps = info["caps"]
        allbits = [(0, "PC 断点"), (1, "数据 watchpoint"), (2, "SET_PC"),
                   (3, "REG_WRITE"), (4, "STEP 三粒度"), (5, "异步事件"),
                   (6, "BURST_R"), (7, "REG_DUMP"), (8, "同步停机"),
                   (9, "RESET_ALL"), (10, "微码写"), (11, "微码断点")]
        self.out("固件      : v%d.%d" % (info["major"], info["minor"]))
        self.out("能力位    : 0x%04X" % caps)
        for i in range(0, len(allbits), 4):
            row = "  ".join("%-14s" % (nm if (caps >> b) & 1 else "(%s 无)" % nm)
                            for b, nm in allbits[i:i + 4])
            self.out("            " + row)

    def _regname_to_idx(self, name):
        n = name.strip().lower()
        if n.startswith("$"):
            n = n[1:]
        if n in REG_IDX:
            return REG_IDX[n]
        if n.startswith("r") and n[1:].isdigit():
            i = int(n[1:])
            if 0 <= i <= 15:
                return i
        raise DbgError("不认识的状态名 %r（可用：r0-r15、" % name
                       + "、".join(sorted(REG_IDX)) + "）")

    def _idx_to_name(self, i):
        if 0 <= i <= 15:
            return "r%-2d" % i
        for k, v in REG_IDX.items():
            if v == i:
                return k
        return "?"

    def _report_stop(self, s):
        """把停机原因 + PC 打出来 —— 断点/单步之后最想看的就是这两样。"""
        rs = R_NAME.get(s["stop_reason"], str(s["stop_reason"]))
        st, pc, _ = self.d.rreg(REG_IDX["cur_pc"])
        pcs = "0x%08X" % pc if (st == ST_OK and pc is not None) else "?"
        extra = ""
        if s["bp_hit_mask"]:
            extra = "  断点槽 " + ",".join(
                str(i) for i in range(4) if (s["bp_hit_mask"] >> i) & 1)
        if not s["at_boundary"]:
            extra += "  ⚠ 停点不在指令边界（异步 HALT/STEP_CYCLE）"
        self.out("停机：%s  PC=%s%s" % (rs, pcs, extra))

    def cmd_reg(self, args):
        if args and args[0] in ("set",):
            args = args[1:]
        if len(args) >= 2:
            # 写：reg r5 1234 / reg pc 100 —— PC 那一窗只读，协议会回 RDONLY
            idx = self._regname_to_idx(args[0])
            val = parse_num(args[1])
            st, back, _ = self.d.wreg(idx, val)
            if st == ST_RDONLY:
                raise DbgError("%s 只读（改 PC 用 `jump`，改状态用内存/重下程序）"
                               % self._idx_to_name(idx))
            if st != ST_OK:
                raise DbgError("写 %s 失败：%s"
                               % (self._idx_to_name(idx), ST_NAME.get(st, st)))
            self.out("%s <- 0x%08X" % (self._idx_to_name(idx), back or 0))
            return
        if args:
            idx = self._regname_to_idx(args[0])
            st, v, _ = self.d.rreg(idx)
            if st != ST_OK:
                raise DbgError("读 %s 失败：%s"
                               % (self._idx_to_name(idx), ST_NAME.get(st, st)))
            self.out("%-9s = 0x%08X" % (self._idx_to_name(idx), v))
            return
        self.ensure_halt()
        st, words = self.d.read_all_regs()
        if st != ST_OK or len(words) != 32:
            raise DbgError("REGDMP 失败：%s" % ST_NAME.get(st, st))
        for i in range(0, 16):
            self.out("r%-2d = 0x%08X" % (i, words[i]))
        self.out("PC       = 0x%08X   CUR_PC = 0x%08X" % (words[0x10], words[0x11]))
        self.out("mpc      = 0x%03X      opcode = 0x%02X" % (words[0x12], words[0x13]))
        self.out("flags    = 0x%02X       cpustat= 0x%X" % (words[0x16], words[0x17]))

    def _do_step(self, gran, args, what):
        n = parse_num(args[0]) if args else 1
        if n <= 0:
            raise DbgError("步数要 > 0")
        self.ensure_halt()
        st, d, _ = self.d.step(n, gran)
        if st != ST_OK:
            raise DbgError("%s 失败：%s" % (what, ST_NAME.get(st, st)))
        s = {"stop_reason": d & 0xFF, "stop_code": (d >> 8) & 0xFF,
             "bp_hit_mask": 0, "at_boundary": True}
        self.out("已走 %d %s" % (n, what))
        self._report_stop(s)

    def cmd_stepi(self, args):
        self._do_step(G_INST, args, "条指令")

    def cmd_stepm(self, args):
        self._do_step(G_MICRO, args, "个微指令")

    def cmd_stepc(self, args):
        self._do_step(G_CYCLE, args, "个时钟")

    @staticmethod
    def _bp_type_name(c):
        return ("PC", "写", "读")[c & 3]

    def cmd_bp(self, args):
        if not args or args[0] in ("list", "l"):
            n = 0
            for i in range(4):
                st, c, _ = self.d.bp_ctl(i)
                if st != ST_OK or not ((c & 1) or (c & 2)):
                    continue
                st2, a, _ = self.d.bp_addr(i)
                self.out("断点 %d: %-2s 0x%08X%s%s"
                         % (i, self._bp_type_name(c), a or 0,
                            "  临时" if (c & 4) else "",
                            "" if (c & 1) else "  (未启用)"))
                n += 1
            if n == 0:
                self.out("（4 个槽都是空的）")
            elif not args:
                self.out("（`b del N` 删一个，`b del all` 删全部）")
            return
        if args[0] in ("del", "d", "delete"):
            if len(args) > 1 and args[1] in ("all", "*"):
                for i in range(4):
                    self.d.bp_clr(i)
                self.out("已删除全部 4 个槽")
                return
            slot = parse_num(args[1]) if len(args) > 1 else 0
            if slot > 3:
                raise DbgError("槽号 0..3（或 `all`）")
            # 先读出来"原来是什么"，删完报出去 —— 空槽也明说，
            # 免得"已删断点 0"看多了之后不知道自己到底删掉了什么。
            st, c, _ = self.d.bp_ctl(slot)
            st2, a, _ = self.d.bp_addr(slot)
            live = (st == ST_OK) and ((c & 1) or (c & 2))
            self.d.bp_clr(slot)
            if live:
                self.out("已删断点 %d（%s 0x%08X%s）"
                         % (slot, self._bp_type_name(c), a or 0,
                            "，临时" if (c & 4) else ""))
            else:
                self.out("槽 %d 本来就是空的" % slot)
            return
        addr = parse_num(args[0])
        typ = BP_PC
        slot = 0
        if len(args) > 1:
            slot = parse_num(args[1])
        st, _, _ = self.d.bp_set(addr, typ, slot)
        if st != ST_OK:
            raise DbgError("下断点失败：%s" % ST_NAME.get(st, st))
        self.out("断点 %d: PC 0x%08X" % (slot, addr))

    def cmd_bpw(self, args):
        if not args:
            raise DbgError("用法：bw ADDR [槽]")
        addr = parse_num(args[0])
        slot = parse_num(args[1]) if len(args) > 1 else 1
        st, _, _ = self.d.bp_set(addr, BP_WR, slot)
        if st != ST_OK:
            raise DbgError("下断点失败：%s" % ST_NAME.get(st, st))
        self.out("断点 %d: 写 0x%08X" % (slot, addr))

    def cmd_bpr(self, args):
        if not args:
            raise DbgError("用法：br ADDR [槽]")
        addr = parse_num(args[0])
        slot = parse_num(args[1]) if len(args) > 1 else 2
        st, _, _ = self.d.bp_set(addr, BP_RD, slot)
        if st != ST_OK:
            raise DbgError("下断点失败：%s" % ST_NAME.get(st, st))
        self.out("断点 %d: 读 0x%08X" % (slot, addr))

    def cmd_jump(self, args):
        if not args:
            raise DbgError("用法：jump ADDR")
        addr = parse_num(args[0])
        self.ensure_halt()
        st, _, _ = self.d.setpc(addr)
        if st != ST_OK:
            raise DbgError("SET_PC 失败：%s" % ST_NAME.get(st, st))
        st, pc, _ = self.d.rreg(REG_IDX["pc"])
        self.out("PC <- 0x%08X（微码时序已复位回取指公操作）" % (pc if st == ST_OK else addr))

    def cmd_runto(self, args):
        if not args:
            raise DbgError("用法：runto ADDR")
        addr = parse_num(args[0])
        st, _, _ = self.d.runto(addr, 3)
        if st != ST_OK:
            raise DbgError("RUN_UNTIL 失败：%s" % ST_NAME.get(st, st))
        self.halted = False
        self.out("跑到 0x%08X 停下…" % addr)
        self._wait_stop()

    def cmd_wd(self, args):
        n = parse_num(args[0]) if args else 0
        st, v, _ = self.d.dmcfg(n)
        if st != ST_OK:
            raise DbgError("DMCFG 失败：%s" % ST_NAME.get(st, st))
        self.out("运行看门狗 = %d 拍%s" % (v or 0, "" if v else "（关）"))

    def cmd_abort(self, args):
        self._no_args(args, "")
        st, _, _ = self.d.abort()
        if st != ST_OK:
            raise DbgError("ABORT 失败：%s" % ST_NAME.get(st, st))
        self.halted = True
        self.out("已中止运行")

    def _wait_stop(self):
        """轮询 STAT 直到停机；期间顺手把调试控制台（P3.5）的输出打出来。

        打印期间目标是被"停等"拖慢的（没有 FIFO：每个字符等主机取走），
        这是设计选择 —— 见 devices/dbg-con/dbg_con.h 与 doc §3.8。
        """
        last_stat = 0.0
        try:
            while True:
                if self.pump_console():
                    continue        # 有输出就立刻接着取，不 sleep
                time.sleep(0.01)
                now = time.time()
                if now - last_stat < 0.03:
                    continue        # STAT 不用太勤：它只用来发现"停了"
                last_stat = now
                st, s, _ = self.d.stat()
                if st != ST_OK or s is None:
                    continue
                if s["halted"]:
                    self.halted = True
                    self.auto_halted = False
                    self.pump_console()     # 停机瞬间可能还有最后几个字符
                    self._report_stop(s)
                    return
        except KeyboardInterrupt:
            self.d.abort()
            self.halted = True
            self.out("\n（Ctrl-C）已中止运行")

    def cmd_con(self, args):
        """调试控制台（P3.5）：程序用 CSR 15 打的字符。

        三种用法：
          con           阻塞模式：连续打印，Ctrl-C 只退出本模式、不停目标
          con on        打开"停在 (dbg) 提示符时自动显示"（**默认就是开的**）
          con off       关掉自动显示（目标不再被"等主机取字符"拖慢）
          con status    看当前开关

        自动显示走后台线程（Target.console_auto_loop）：提示符下也能看到输出，
        不用先敲 `con` 再等。`c wait` / 阻塞式 `con` 期间由它们自己刷，线程让路。
        """
        a = list(args or [])
        if a and a[0] in ("on", "off"):
            if len(a) > 1:
                raise DbgError("用法：con on / con off")
            self.con_auto = (a[0] == "on")
            self.out("调试控制台自动显示：%s%s"
                     % ("开" if self.con_auto else "关",
                        "" if self.con_auto else
                        "（程序打的字符会被 DM 丢弃；`con on` 恢复）"))
            return
        if a and a[0] in ("status", "st"):
            if len(a) > 1:
                raise DbgError("用法：con status")
            self.out("调试控制台自动显示：%s" % ("开" if self.con_auto else "关"))
            return
        if a:
            raise DbgError("用法：con / con on / con off / con status")
        self.out("控制台模式：Ctrl-C 退出（目标继续跑；要停机用 `abort`）")
        try:
            while True:
                if self.pump_console():
                    continue
                time.sleep(0.01)
        except KeyboardInterrupt:
            self.out("\n（退出控制台模式；目标仍在跑）")

    def cmd_help(self, args):
        self._no_args(args, "")
        # 直接从模块 docstring 里取"命令"那一节，免得帮助和实现两处各写一份
        doc = __doc__ or ""
        m = re.search(r"^命令（.*?\n-+\n(.*?)\n\n", doc, re.S | re.M)
        self.out(m.group(1) if m else "（帮助文本没取到，见本文件顶部注释）")

    # 保留名字但本协议做不到的 —— 明确报错，别让它静默消失
    def _unsupported(self, why):
        def fn(args):
            raise DbgError("本命令没有实现：%s\n"
                           "  （P3 已经把断点/单步/寄存器读写/流式读都加上了；"
                           "这一条是别的原因，见 tops/dbg 的文档）" % why)
        return fn

    def dispatch(self):
        """命令表：名字 -> 处理函数。缩写与 tbs/debugger-v2/DESIGN.md 对齐。"""
        return {
            "help": self.cmd_help, "h": self.cmd_help,
            "ping": self.cmd_ping, "p": self.cmd_ping,
            "id": self.cmd_id,
            "stat": self.cmd_stat, "st": self.cmd_stat,
            "halt": self.cmd_halt,
            "cont": self.cmd_cont, "c": self.cmd_cont,
            "reset": self.cmd_reset, "rs": self.cmd_reset,
            "dump": self.cmd_dump, "d": self.cmd_dump,
            "dis": self.cmd_dis,
            "load": self.cmd_load, "l": self.cmd_load,
            "wmem": self.cmd_wmem,
            # `w` / `write` 单独敲（没带子命令）：给出正确用法，别只说"不认识"
            "w": self.cmd_wmem, "write": self.cmd_wmem,
            "quit": None, "q": None,

            # ---- P3 新增 ----
            "reg": self.cmd_reg, "r": self.cmd_reg,
            "stepi": self.cmd_stepi, "si": self.cmd_stepi,
            "stepm": self.cmd_stepm, "smi": self.cmd_stepm,
            "stepc": self.cmd_stepc, "scy": self.cmd_stepc,
            "n": self.cmd_stepi, "s": self.cmd_stepi,
            "break": self.cmd_bp, "b": self.cmd_bp,
            "bw": self.cmd_bpw, "br": self.cmd_bpr,
            "jump": self.cmd_jump, "j": self.cmd_jump,
            "runto": self.cmd_runto,
            "abort": self.cmd_abort,
            "con": self.cmd_con,
            "wd": self.cmd_wd,
            "x": self.cmd_dump,

            # 协议层就没有的能力（保留名字，别静默消失）
            "wave": self._unsupported("VCD 导出（只有仿真侧有）"),
            "wv": self._unsupported("VCD 导出（只有仿真侧有）"),
        }


# ---------------------------------------------------------------- 命令解析
def split_cmd(line):
    """把一行切成 (命令名, 参数)，并处理 `dump mem` / `d m` 这种两级写法。

    返回 (name, args, sub)：sub 是二级子命令（dump/write 用），其余为 None。
    """
    toks = line.split()
    if not toks:
        return None, [], None
    name, rest = toks[0], toks[1:]
    # `d m ADDR CNT` / `dump mem ADDR CNT`：
    # 把命令名统一成 dump，二级词收进 args[0] 之前的标志位
    sub = None
    if name in ("d", "dump") and rest and rest[0] in ("m", "mem"):
        name, sub, rest = "dump", "mem", rest[1:]
    elif name in ("d", "dump") and rest and rest[0] in ("r", "reg"):
        name, sub, rest = "reg", "reg", rest[1:]
    elif name == "p" and rest and rest[0].startswith("$"):
        # `p $pc` 是 gdb 的习惯 —— 但 `p` 已经是 ping 的缩写，
        # 所以只在参数带 `$` 时改判成"打印一个状态"，别把 ping 挤掉。
        name, sub, rest = "reg", None, rest
    elif name in ("w", "write") and rest and rest[0] in ("m", "mem"):
        name, sub, rest = "wmem", "mem", rest[1:]
    return name, rest, sub


# ---------------------------------------------------------------- REPL
def exec_command(fn, args):
    """跑一条命令，把各种失败统一成 DbgError，并且**只打印一遍**。

    为什么需要这层：`dbg_host.py` 的 `assemble()` / `compile_c()` 失败时用
    `sys.exit(消息)` 报错，而 `sys.exit` 会自己往 stderr 打一遍 —— 我们不截
    就变成"同一条汇编错误显示两次"。这里把它转成 DbgError，由调用方带 `!!`
    前缀打一次。
    """
    err = io.StringIO()
    try:
        with contextlib.redirect_stderr(err):
            fn(args)
    except SystemExit as e:
        detail = e.code if isinstance(e.code, str) else ""
        detail = detail.strip() or err.getvalue().strip()
        raise DbgError(detail or "命令中止（无更多信息）")
    except DbgError:
        raise                      # 本来就是"预期内的失败"，原样交给调用方
    except Exception as e:
        # 主机侧自己出了错（比如新加的命令忘了写进 OfflineDbg）—— 打印 traceback
        # 会把整个 REPL 崩掉，而这个终端是拿来调板子的，不该被自己的 bug 带走。
        # 要现场就设 DBG_TRACE=1 让它照常抛。
        if os.environ.get("DBG_TRACE"):
            raise
        raise DbgError("主机侧异常（不是板子的问题）：%s: %s\n"
                       "  命令已中止，会话可以继续。要看现场：DBG_TRACE=1 重跑。"
                       % (type(e).__name__, e))


def run_repl(tgt):
    cmds = tgt.dispatch()
    try:
        import readline
    except ImportError:
        readline = None

    if readline:
        try:
            readline.read_history_file(HISTORY)
        except OSError:
            pass
        readline.set_history_length(500)

        # ⚠ readline 默认把 '/' 也算词边界（实测 delims =
        #   ' \t\n`~!@#$%^&*()-=+[{]}\\|;:\'",<>/?'，斜杠确实在里面）。
        #   不改的话，在 `l build/` 上按 Tab，它交给补全器的 text 只有斜杠
        #   **后面**那截（这里是空串），于是 glob('*') 变成列当前目录 ——
        #   现象就是"Tab 完全无视我敲的路径"。
        #
        #   而且这**不能**靠在补全器里自己重算词首来绕：readline 会拿它自己
        #   的 begidx/endidx 去替换文本，我返回的 `build/gpio_blink.hex`
        #   会被插到斜杠**后面**，变成 `l build/build/gpio_blink.hex`。
        #   必须让它的词边界和我的一致，所以这里从 delims 里拿掉 '/'。
        readline.set_completer_delims(
            readline.get_completer_delims().replace("/", ""))

        def completer(text, state):
            if readline.get_begidx() == 0:
                # 光标还在第一个词里 -> 补命令名
                opts = [c for c in sorted(cmds) if c.startswith(text)]
            else:
                # 越过空格 -> 按文件路径补
                opts = []
                for p in sorted(glob.glob(text + "*")):
                    b = os.path.basename(p)
                    # 前缀里没写点，就不列隐藏项（跟 bash 的习惯一致）
                    if b.startswith(".") and not os.path.basename(text).startswith("."):
                        continue
                    # 目录补上 '/'，否则补完还得自己敲一下才能继续往下补
                    opts.append(p + "/" if os.path.isdir(p) else p)
            return opts[state] if state < len(opts) else None

        readline.set_completer(completer)

        # 候选列表只打**文件名**，不打目录前缀（对齐 bash / gdb 的观感）。
        #
        # readline 默认把补全器返回的字符串**原样回显**，所以 `l /tmp/<Tab><Tab>`
        # 会打成 /tmp/a.vvp、/tmp/b.vvp ……；而 bash 打的是 a.vvp、b.vvp。
        # 差别只在**显示**上 —— 返回给 readline 用于插入的必须仍是带路径的完整串，
        # 否则补完变成 `l a.vvp`，命令直接错。所以这里用显示钩子单独排版。
        def display_matches(substitution, matches, longest):
            names = [os.path.basename(m.rstrip("/")) or m for m in matches]
            width = shutil.get_terminal_size((80, 24)).columns
            cell = max(len(n) for n in names) + 2
            ncol = max(1, width // cell)
            nrow = (len(names) + ncol - 1) // ncol
            print()
            for r in range(nrow):
                # 列优先排列（和 ls / readline 一样），竖着读更顺
                print("".join(n.ljust(cell) for n in names[r::nrow]).rstrip())

        if hasattr(readline, "set_completion_display_matches_hook"):
            readline.set_completion_display_matches_hook(display_matches)

        readline.parse_and_bind("tab: complete")

    tgt.out("myrisc32-none-abi-dbg —— 板上 DM 调试终端。`help` 看命令，`q` 退出。")
    if tgt.con_auto:
        tgt.out("（调试控制台默认开：停在提示符时会显示程序用 CSR 15 打的字符；"
                "`con off` 关闭）")
    tgt.out("")

    prompt = "(dbg) "
    tgt.con_prompt = prompt

    # 后台线程：停在提示符时就把目标控制台字符显示出来（P3.5）。
    #   离线替身没有串口，不启动；它和主线程共用 tgt.io_lock，命令在跑时让路。
    stop_evt = threading.Event()
    con_th = None
    if not isinstance(tgt.d, OfflineDbg):
        con_th = threading.Thread(target=tgt.console_auto_loop, args=(stop_evt,),
                                  name="dbg-console", daemon=True)
        con_th.start()
    try:
        while True:
            try:
                line = input(prompt)
            except EOFError:
                print()
                break
            except KeyboardInterrupt:
                # 交互里 Ctrl+C 不当退出：只说一句，免得长 dump 时误杀会话
                print("\n（Ctrl+C 已忽略；退出请用 `q`）")
                continue

            line = line.strip()
            if not line or line.startswith("#"):
                continue
            # 一行可以写多条：`halt ; r`。**不要**再把多余的词当参数静默丢掉 ——
            # 曾经就是这样，用户以为 `r` 跑了其实没有。
            for part in line.split(";"):
                part = part.strip()
                if not part or part.startswith("#"):
                    continue
                name, args, sub = split_cmd(part)
                fn = cmds.get(name)
                if fn is None and name in ("quit", "q"):
                    return
                if fn is None:
                    print("!! 未知命令 %r；`help` 看命令表" % name)
                    continue
                # 整条命令都在锁里跑：后台控制台线程不会把 0x04 CON 插进一笔
                # 正在进行的事务（尤其 BURST_W 的"请求+载荷"）中间。RLock，
                # `c wait` / 阻塞式 `con` 期间也安全（它们自己刷控制台）。
                with tgt.io_lock:
                    try:
                        exec_command(fn, args)
                    except DbgError as e:
                        print("!! %s" % e)
    finally:
        stop_evt.set()
        if con_th is not None:
            con_th.join(timeout=2.0)
        if readline:
            try:
                readline.write_history_file(HISTORY)
            except OSError:
                pass


def run_script(tgt, src, echo):
    """非交互跑一串命令。stdin 不是 tty 时自动走这条路 —— 也是回归测试的入口。

    任何命令失败 -> 打印后**立刻停止**并返回 1，这样脚本的退出码有意义。
    """
    cmds = tgt.dispatch()
    lines = src.readlines() if hasattr(src, "readlines") else src
    bad = 0
    for lineno, raw in enumerate(lines, 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if echo:
            print("(dbg) %s" % line)
        # 和交互模式一样支持 `;` 分隔（两边行为不一致会很难查）
        stop = False
        for part in line.split(";"):
            part = part.strip()
            if not part or part.startswith("#"):
                continue
            name, args, sub = split_cmd(part)
            fn = cmds.get(name)
            if name in ("quit", "q"):
                return 1 if bad else 0
            if fn is None:
                print("!! %d: 未知命令 %r" % (lineno, name))
                bad += 1
                stop = True
                break
            try:
                exec_command(fn, args)
            except DbgError as e:
                print("!! %d: %s" % (lineno, e))
                bad += 1
                stop = True
                break
        if stop:
            break
    return 1 if bad else 0


# ---------------------------------------------------------------- 连接
def connect(port, baud, tries, verbose):
    """连上并 PING 通过。没给 --port 就自己找。

    候选顺序 ttyUSB1 -> ttyUSB0 -> 其余：Tang Nano 20K 的 BL616 出两个口，
    通常 if01-port0（UART 通道）是 ttyUSB1。只认真实存在的设备，
    这样 Dbg() 里的 sys.exit 才不会被一堆"设备不存在"刷屏。
    """
    if port:
        cands = [port]
    else:
        cands = []
        for p in ("/dev/ttyUSB1", "/dev/ttyUSB0"):
            if os.path.exists(p):
                cands.append(p)
        for p in sorted(glob.glob("/dev/ttyUSB*")):
            if p not in cands:
                cands.append(p)
    if not cands:
        sys.exit("找不到任何 /dev/ttyUSB*。板子插好了吗？")
        return None, None

    errs = []
    for p in cands:
        if not os.path.exists(p):
            errs.append("%s: 设备不存在" % p)
            continue
        try:
            d = Dbg(p, baud, tries, verbose)
        except SystemExit as e:
            errs.append("%s: 打开失败：%s" % (p, e))
            continue
        st, dat, n = d.ping()
        if st == ST_OK and dat == PING_MAGIC:
            return d, p
        errs.append("%s: PING status=%s data=%s"
                    % (p, ST_NAME.get(st, st), "----" if dat is None else "%08x" % dat))
        try:
            d.ser.close()
        except Exception:
            pass
    sys.exit("候选串口都没连上 DM：\n    " + "\n    ".join(errs) + "\n"
             "  依次查：① 板子上跑的是不是带 -D DBG 的比特流（掉电/按键复位就没了）；\n"
             "          ② 调试器是不是停在 BL616 自己的控制台里（本工具会自动切回）；\n"
             "          ③ 端口/波特率（本工具默认 115200，与比特流里的 dbg_reload 对应）")


def main():
    ap = argparse.ArgumentParser(
        description="板上 DM 的交互式调试终端（gdb 式单行 REPL）",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="stdin 不是 tty 时会自动按脚本模式逐行执行，便于管道与回归测试。")
    ap.add_argument("--port", default=None, help="默认自动找 /dev/ttyUSB1 -> ttyUSB0")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--tries", type=int, default=10, help="单笔最多重传次数，默认 10")
    ap.add_argument("--script", metavar="FILE",
                    help="从文件逐行读命令（非交互；失败即停并置退出码 1）")
    ap.add_argument("-v", "--verbose", action="store_true", help="打印每笔原始字节")
    # 确认**默认开**，所以只提供"关掉"的开关。`--yes` / `-y` 是别名，
    # 留给"我就是要一把梭"的脚本场景；两个名字都写出来是为了自解释：
    # `--no-mmio-confirm` 说的是"关掉什么"，`--yes` 说的是"我确认了"。
    ap.add_argument("--no-mmio-confirm", "--yes", "-y",
                    dest="no_mmio_confirm", action="store_true",
                    help="关闭「写 MMIO 前确认」——**默认是开的**。"
                         "写外设可能触发中断 / 改所有权 / 直接点亮 LED，"
                         "一次地址笔误的代价和写 RAM 不是一个量级；"
                         "非交互（脚本 / 管道）模式下默认会直接拒绝，"
                         "要用脚本写 MMIO 就必须显式给这个开关")
    ap.add_argument("--no-connect", action="store_true",
                    help="离线模式：不连板子，起一个只会报错的替身目标。"
                         "界面 / Tab 补全 / help 可用，碰总线的一律报错。"
                         "（dbg_ui_test.py 就是靠它做到不依赖板子的）")
    args = ap.parse_args()

    if args.no_connect:
        print("--no-connect：离线模式，不连板子（界面可用；碰总线的一律报错）")
        tgt = Target(OfflineDbg(), "(离线)",
                     mmio_confirm=not args.no_mmio_confirm)
    else:
        d, port = connect(args.port, args.baud, args.tries, args.verbose)
        tgt = Target(d, port, mmio_confirm=not args.no_mmio_confirm)

    if args.script:
        with open(args.script) as f:
            return run_script(tgt, f, echo=args.script is not None)
    if not sys.stdin.isatty():
        return run_script(tgt, sys.stdin, echo=True)
    run_repl(tgt)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("\n中断。板子可能停在 HALT —— 重新跑本工具敲 `c`，或按板上按键复位。")
        sys.exit(130)
