#!/usr/bin/env python3
"""devices/uart 上板测试 —— PC 侧校验

配合 tops/uart-test/uart_test_top.v 使用。板上外壳的行为:

  1. 上电 / 按 KEY1 复位后, 发一行 "MyRISC-32 UART OK\\r\\n"
  2. 然后循环: 武装 RX -> 收一字节 -> 原样回显

所以本脚本测三件事:

  A. banner  —— 验 TX 通路 + 波特率
  B. 回显    —— 验 RX 通路 + RX->TX 全环路
  C. 位图案  —— 用 0x55 / 0xAA / 0x00 / 0xFF 等对抗性图案抓位序与帧错

为什么必须"发一个等一个"
------------------------
  板上 devices/uart 的 RX 目前是**单次触发**: 每收一个字节都要重写 addr1=1
  重新武装, 而重新武装发生在回显之后。所以连发的第二个字节必然被丢弃。
  主机必须等回显到了再发下一个 —— 本脚本就是按这个节奏写的。

用法
----
  python3 host_test.py --port /dev/ttyUSB1
  python3 host_test.py --port /dev/ttyUSB1 --no-prompt    # 不按复位键
"""

import argparse
import sys
import time

try:
    import serial
except ImportError:
    sys.exit("需要 pyserial:  pip install pyserial")


BANNER = b"MyRISC-32 UART OK\r\n"


def drain(ser, seconds):
    """固定时长读空并丢弃, 返回丢弃的字节数。

    不能只调 reset_input_buffer(): FT2232H 芯片内部还有一级 RX 缓冲, 那一级的
    积压要靠真正把数据读出来才清得掉, 否则会误判成"刚收到一大串"。
    """
    t0 = time.time()
    n = 0
    while time.time() - t0 < seconds:
        c = ser.read(1)  # timeout=0 -> 立即返回, 不会阻塞整个 timeout
        if c:
            n += 1
        else:
            time.sleep(0.0005)
    return n


def read_exact(ser, n, timeout):
    """在 timeout 秒内尽量读满 n 字节, 返回实际读到的 bytes。"""
    buf = bytearray()
    t0 = time.time()
    while len(buf) < n and time.time() - t0 < timeout:
        c = ser.read(1)
        if c:
            buf += c
        else:
            time.sleep(0.0005)
    return bytes(buf)


def hexs(b):
    return " ".join("%02X" % x for x in b) if b else "(无)"


def main():
    ap = argparse.ArgumentParser(description="devices/uart 上板测试")
    ap.add_argument("--port", default="/dev/ttyUSB1",
                    help="FT2232H 的 UART 通道 (JTAG 是 ttyUSB0, UART 是 ttyUSB1)")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--echo-timeout", type=float, default=1.0,
                    help="单个字节回显的等待上限(秒)")
    ap.add_argument("--no-prompt", action="store_true",
                    help="不提示按 KEY1 (此时不要校验 banner)")
    args = ap.parse_args()

    ser = serial.Serial(args.port, args.baud, timeout=0)
    fails = 0
    checks = 0

    try:
        print("端口 %s @ %d baud" % (args.port, args.baud))

        # ---------------- 清掉开机以来的积压 ----------------
        n = drain(ser, 1.5)
        print("清空积压: 丢弃 %d 字节" % n)

        # ---------------- A. banner ----------------
        print("")
        print("=== A. banner (验 TX 通路 + 波特率) ===")
        if args.no_prompt:
            ser.reset_input_buffer()
            print("(--no-prompt: 跳过 banner 校验)")
        else:
            try:
                input("请按一下板上的 KEY1 (rst) 复位, 然后回车继续... ")
            except EOFError:
                pass
            buf = bytearray()
            t0 = time.time()
            while len(buf) < len(BANNER) and time.time() - t0 < 3.0:
                c = ser.read(1)
                if c:
                    buf += c
                else:
                    time.sleep(0.0005)
            got = bytes(buf)
            checks += 1
            if got == BANNER:
                print("[ ok ] banner 正确: %r" % got)
            elif BANNER in got:
                print("[ ok ] banner 正确 (前面有 %d 字节杂音)" % (got.index(BANNER)))
            else:
                fails += 1
                print("[FAIL] banner 不符")
                print("       收到: %r" % got)
                print("       期望: %r" % BANNER)
                if not got:
                    print("       排查: 是否已 make just_run? 端口是否 %s? LED0 是否在慢闪?"
                          % args.port)

        # ---------------- A2. 复位回路探测 ----------------
        # 正确的外壳发完 banner 就停在 P_ARM 等字节, 一个字都不该再发。
        # 如果静默窗口里还在收数据, 说明外壳被反复复位 (每次复位重发 banner)。
        print("")
        print("=== A2. 复位回路探测 (静默 1 秒, 板子应该什么都不发) ===")
        n = drain(ser, 1.0)
        checks += 1
        if n == 0:
            print("[ ok ] 静默 1 秒无数据 -> 外壳停在 P_ARM 等字节, 正常")
        elif n >= len(BANNER):
            fails += 1
            print("[FAIL] 静默 1 秒收到 %d 字节 -> 外壳被反复复位 (每次复位重发 banner)" % n)
            print("       排查: 看 LED1 (pin 16) —— 它直接显示 rst 脚电平, 在闪就是这个脚不稳")
            print("       逻辑层已排除: FSM 里没有 P_ARM/P_ECHO 回到 banner 的路径,")
            print("                     综合后 rst_cnt/rst_hi 也确认是正确的下降计数器")
        else:
            print("[warn] 静默 1 秒收到 %d 字节 (少于一行 banner, 可能是残留回声)" % n)

        # ---------------- B / C. 回显 ----------------
        patterns = [0x55, 0xAA, 0x00, 0xFF, 0x01, 0x80, 0x7F, 0x0D, 0x0A]
        ramp = list(range(0x20, 0x7F))
        suites = [("B. 对抗位图案", patterns),
                  ("C. 可打印 ASCII 递增", ramp)]

        for name, seq in suites:
            print("")
            print("=== %s (%d 字节, 逐字节发-等-收) ===" % (name, len(seq)))
            bad = []
            for b in seq:
                ser.write(bytes([b]))
                ser.flush()
                chk = read_exact(ser, 1, args.echo_timeout)
                checks += 1
                if chk != bytes([b]):
                    bad.append((b, chk))
            if bad:
                fails += 1
                print("[FAIL] %d/%d 个字节回显错误" % (len(bad), len(seq)))
                for b, chk in bad[:8]:
                    print("       发 0x%02X  收到 %s" % (b, hexs(chk)))
                if len(bad) > 8:
                    print("       ... 还有 %d 个" % (len(bad) - 8))
            else:
                print("[ ok ] %d 个字节全部原样回显" % len(seq))

        # ---------------- 汇总 ----------------
        print("")
        if fails == 0:
            print("###### host_test: PASS  (%d 项检查) ######" % checks)
            return 0
        print("###### host_test: FAIL  (%d 项失败 / %d 项检查) ######" % (fails, checks))
        return 1

    finally:
        ser.close()


if __name__ == "__main__":
    sys.exit(main())
