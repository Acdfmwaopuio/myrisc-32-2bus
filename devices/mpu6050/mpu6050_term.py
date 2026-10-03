#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""mpu6050_term.py -- 用户串口终端：跟板上 mpu6050_bb 的菜单交互

    python3 devices/mpu6050/mpu6050_term.py            # 自动找 CH340（用户口）
    python3 devices/mpu6050/mpu6050_term.py --port /dev/ttyUSB2

它做什么
--------
    把本地终端设成 raw 模式，接在 **用户串口**（uart_dev，pin73/74）上：
    你敲的每个键直接送到板上，板上回的都直接打出来。退出用 **Ctrl-]**。

    与调试口（SIPeed 调试器 / DM）**不是同一个口**——那个跑 dbg_host.py。
    两个口同时开着没问题：程序是靠调试口下载的，交互走用户口。

端口怎么认（重要）
------------------
    ttyUSB 的**编号会漂**，别按编号认。按 by-id：
      usb-1a86_USB_Serial-if00-port0        -> CH340  **用户口**（就是这里要的）
      usb-SIPEED_USB_Debugger_*-if01-port0  -> 板载调试器 UART = 调试口
      usb-SIPEED_USB_Debugger_*-if00-port0  -> 板载调试器 JTAG（不是串口）
    本脚本默认按 by-id 找 `usb-1a86_*`。

板上按键（详见 devices/mpu6050/README.md）
----------------------------------------
    i  WHO_AM_I      w  唤醒        a  读加速度/温度/陀螺
    s  扫总线        x  软复位      p  打印 GPIO ODR/IDR（接线自检）
    h  帮助
"""

import argparse
import glob
import os
import select
import sys
import time

try:
    import serial
except ImportError:
    sys.exit("需要 pyserial： pip install pyserial")

BYID_PATTERNS = (
    "/dev/serial/by-id/usb-1a86_*",     # CH340（常见的外部 USB-TTL）
    "/dev/serial/by-id/*FT232*",
    "/dev/serial/by-id/*CP210*",
)


def find_user_port():
    for pat in BYID_PATTERNS:
        hits = sorted(glob.glob(pat))
        if hits:
            return os.path.realpath(hits[0])
    import serial.tools.list_ports as lp
    ports = list(lp.comports())
    if not ports:
        return None
    # 排除板载调试器（SIPEED/BL616）
    cand = [p.device for p in ports
            if "SIPEED" not in (p.manufacturer or "").upper()
            and "SIPEED" not in (p.product or "").upper()]
    return cand[0] if cand else ports[0].device


def main():
    ap = argparse.ArgumentParser(description="MPU6050 用户串口终端")
    ap.add_argument("--port", default=None, help="默认按 by-id 自动找 CH340")
    ap.add_argument("--baud", type=int, default=115200)
    args = ap.parse_args()

    port = args.port or find_user_port()
    if not port:
        sys.exit("找不到用户串口。插上 USB-TTL 后：ls -l /dev/serial/by-id/")

    print("串口 %s @ %d 8N1" % (port, args.baud))
    try:
        ser = serial.Serial(port, args.baud, timeout=0)
    except Exception as e:
        sys.exit("打不开 %s：%s\n（是不是被别的程序占着？比如 miniterm / screen）"
                 % (port, e))

    print("已连接。按 'h' 看板上命令，Ctrl-] 退出。")
    print("-" * 60)

    fd = sys.stdin.fileno()
    old = None
    if sys.stdin.isatty():
        import termios
        import tty
        old = termios.tcgetattr(fd)
        tty.setraw(fd)

    try:
        while True:
            r, _, _ = select.select([fd, ser.fileno()], [], [], 0.2)
            if fd in r:
                b = os.read(fd, 1024)
                if not b:
                    break
                if b"\x1d" in b:          # Ctrl-]
                    break
                ser.write(b)
            if ser.fileno() in r:
                d = ser.read(4096)
                if d:
                    # 把 \n 补成 \r\n，raw 模式下才不"阶梯状"
                    sys.stdout.write(d.decode("utf-8", "replace"))
                    sys.stdout.flush()
    except KeyboardInterrupt:
        pass
    finally:
        if old is not None:
            import termios
            termios.tcsetattr(fd, termios.TCSADRAIN, old)
        ser.close()
        print("\n-- 已断开 --")


if __name__ == "__main__":
    main()
