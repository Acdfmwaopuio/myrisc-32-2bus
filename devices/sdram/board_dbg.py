#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""devices/sdram/board_dbg.py —— 板上测试共用的调试模块（DM）小工具。

为什么单独一层
--------------
DM 的总线口**就是主机口 0（CPU 那个口）**：它和 CPU 一样既能访问内存也能访问
MMIO，可用与否由北桥的译码表当场判定（见 `tops/dbg/dbg_host.py` 文件头）。
`devices/sdram/` 下几支板上测试只共用这几件小事：

  * **找串口**：板载 BL616 出两个口，`if01` 是 UART 通道（DM 就是它）。
    编号会漂，所以先按 `by-id` 认，再退回 ttyUSB1/2/0。
  * **LB/SB/rd32 薄封装**：LB 只回 **1 个字节**（dbg.v 的 P_LBW 直接取
    `b_rdata[7:0]`，不做道选择）。
      - 对**窗口语义**的设备（BSRAM、SDRAM 窗口）设备侧会按 `addr[1:0]` 移位，
        所以 LB/SB 就是真正的字节操作；
      - 对**字宽 MMIO 寄存器**（bus_ctrl、SDRAM 配置口）它们不看 `byte_en`：
        LB 恒读回低字节，SB 把字节复制到 4 条道再整字写进去 —— 所以
        **32 位寄存器既读不全也写不整**。要写整字只能靠 CPU 程序（`sw`）。
        这条很容易踩，`board_dm_test.py` 里专门记了一笔。
"""

import glob
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "tops", "dbg"))
import dbg_host as H          # noqa: E402


def port_candidates():
    """DM 串口候选：先 by-id（编号会漂），再按常见编号兜底"""
    cands = sorted(glob.glob("/dev/serial/by-id/usb-SIPEED_USB_Debugger_*-if01-port0"))
    cands += ["/dev/ttyUSB1", "/dev/ttyUSB2", "/dev/ttyUSB0"]
    return cands


def open_dbg(port=None):
    """打开 DM 并 PING；返回 Dbg 实例（失败就 sys.exit，附上试过的口）"""
    tried = []
    for p in ([port] if port else port_candidates()):
        if p in tried:
            continue
        tried.append(p)
        try:
            d = H.Dbg(p, 115200, 10, False)
        except SystemExit as e:
            print("  -- %s 打不开：%s" % (p, str(e).splitlines()[0]))
            continue
        d.drain(0.3)
        st, dat, _ = d.ping()
        if st == H.ST_OK and dat == H.PING_MAGIC:
            print("链路：%s  PING ok" % p)
            return d
        print("  -- %s PING 失败（status=%s data=%s）"
              % (p, H.st_name(st), "?" if dat is None else "0x%08x" % dat))
        try:
            d.ser.close()
        except Exception:
            pass
    sys.exit("没有可用的 DM 串口（试过：%s）\n"
             "  查：板子跑的是不是 tops/dbg 的比特流？调试器有没有停在 BL616 控制台？"
             % ", ".join(tried))


def user_uart_candidates():
    """**用户串口**（UART1，pin 73/74）在主机侧的候选。

    和 DM 那个口（SIPEED if01）**不是**同一个：板上实测用户串口是外挂的 CH340，
    `usb-1a86_USB_Serial-if00-port0 -> /dev/ttyUSB2`。
    ⚠ 别把同一个设备开两次（两条路径指的是同一块 CH340，字节会被两边分掉）。
    """
    cands = sorted(glob.glob("/dev/serial/by-id/usb-1a86_USB_Serial-*-port0"))
    cands += ["/dev/ttyUSB2", "/dev/ttyUSB0"]
    return cands


def open_user_uart(port=None):
    """打开用户串口（115200）。打开失败返回 None —— 串口只是给人看的，
    判定仍然靠 RAM 里的结果块。"""
    try:
        import serial
    except ImportError:
        print("  （没装 pyserial，跳过用户串口）")
        return None
    for p in ([port] if port else user_uart_candidates()):
        try:
            s = serial.Serial(p, 115200, timeout=0.05)
            s.reset_input_buffer()
            return s
        except Exception:
            continue
    print("  （用户串口打不开，跳过；判定只看结果块）")
    return None


def lb(d, a):
    """读一个字节 -> (status, byte|None)"""
    st, v, _ = d.lb(a)
    return st, (None if v is None else (v & 0xFF))


def sb(d, a, v):
    """写一个字节 -> status"""
    return d.sb(a, v)[0]


def rd32(d, a):
    """把 4 个连续地址的字节拼成 32 位（小端）。

    ⚠ 只对**窗口语义**的设备成立（设备侧按 addr[1:0] 移位）。字宽 MMIO 寄存器
      读 4 次只会拿到同一个低字节 —— 那种寄存器只能由 CPU 程序的 `lw` 读。
    """
    b = []
    for k in range(4):
        st, v = lb(d, a + k)
        b.append(0 if v is None else v)
    return b[0] | (b[1] << 8) | (b[2] << 16) | (b[3] << 24)
