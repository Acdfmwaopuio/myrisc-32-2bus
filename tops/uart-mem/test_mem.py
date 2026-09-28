#!/usr/bin/env python3
"""UART 控内存原型 —— 带重传的上板测试

为什么要重传
------------
多轮实测发现响应会**偶发单字节出错**, 例如 PING 的 data 从 0x114514 变成
0x114528 —— 正好是左移一位(0x14 -> 0x28), 典型的位对齐抖动: 接收端晚采了一个
位, bit0 采到了起始位(0), 于是整体左移。伴随的现象就是 sum 校验失败。

请求方向同样偶尔会错, 在 DM 那边表现为回 SUM_ERR。

这类错误在物理链路上是**根除不了的**(没有 CRC、没有差分、没有屏蔽), 正确做法是
在主机侧做重传: 一笔失败就重发同一帧, 最多 10 次。

重传在这里是安全的: 当前三条 op(PING / LB / SB)全部幂等。
  - LB/PING 只读, 重发无副作用;
  - SB 写同一个地址同一个值, 重发结果相同;
  - 更关键的是: DM 收到 sum 错的帧只会回 SUM_ERR, **不会执行**, 所以被噪声毁掉
    的那一笔本身没有产生副作用, 重发就是干净的一次。
将来加"自增地址""批量写"这类非幂等命令时, 就必须像 doc §2.2 那样引入 SEQ 号,
才能区分"这是重传的响应"和"上一笔迟到的响应"。

用法
----
  python3 test_mem.py                 # 默认 /dev/ttyUSB1
  python3 test_mem.py /dev/ttyUSB0    # 指定串口
"""

import serial
import sys
import time

PORT  = sys.argv[1] if len(sys.argv) > 1 else '/dev/ttyUSB1'
BAUD  = 115200
TRIES = 10            # 单笔最多重传次数

s = serial.Serial(PORT, BAUD, timeout=0.3)


def rd(n, tmo=0.5):
    b = b''
    t = time.time()
    while len(b) < n and time.time() - t < tmo:
        b += s.read(n - len(b))
    return b


def drain(t=0.05):
    """丢掉半截/错位的残留字节。

    不丢的话, 上一笔剩下的那几个字节会被当成下一笔响应的开头, 于是一路错位下去 ——
    实测里"偶发错误"很容易变成"连续几笔都对不上"就是这个原因。
    """
    t0 = time.time()
    while time.time() - t0 < t:
        if not s.read(64):
            time.sleep(0.001)


def frame(op, addr=0, data=0):
    b = [op, addr & 255, (addr >> 8) & 255, (addr >> 16) & 255, (addr >> 24) & 255,
         data & 255, (data >> 8) & 255, (data >> 16) & 255, (data >> 24) & 255]
    return bytes(b + [sum(b) & 255])


def xfer1(op, addr=0, data=0):
    """一笔, 不重传。返回 (好坏, status, data, 原始字节)"""
    s.reset_input_buffer()
    s.write(frame(op, addr, data))
    s.flush()
    r = rd(6)
    if len(r) != 6:
        return False, None, None, r
    if (sum(r[:5]) & 255) != r[5]:
        return False, r[0], int.from_bytes(r[1:5], 'little'), r
    return True, r[0], int.from_bytes(r[1:5], 'little'), r


def xfer(op, addr=0, data=0, expect=None, tries=TRIES):
    """带重传的一笔。

    expect 给定时(用于 SB), 还要求返回的 data 低字节等于写入值 —— 这样连
    "请求被噪声改了、DM 照做写错了"这种也能发现。
    返回 (成功?, data, 尝试次数, 最后一次原始字节, 失败样本列表)
    """
    fails = []
    r = b''
    for i in range(1, tries + 1):
        ok, st, d, r = xfer1(op, addr, data)
        if ok and st == 0 and (expect is None or (d & 255) == (expect & 255)):
            return True, d, i, r, fails
        fails.append((i, st, d, r))
        drain(0.05)
    return False, None, tries, r, fails


def one(name, op, addr=0, data=0, expect=None):
    ok, d, n, r, fails = xfer(op, addr, data, expect)
    tag = 'OK  ' if ok else 'FAIL'
    retry = '' if n == 1 else '  (重传 %d 次)' % (n - 1)
    print('%-5s %s data=%s%s' % (name, tag, hex(d) if d is not None else '----', retry))
    return ok


def main():
    print('端口 %s @ %d baud   单笔最多重传 %d 次' % (PORT, BAUD, TRIES))
    drain(0.3)

    print()
    print('=== 基本往返 (带重传) ===')
    bad = 0
    bad += not one('PING', 0x00)
    bad += not one('SB',   0x20, 0x0100, 0xA5, expect=0xA5)
    bad += not one('LB',   0x10, 0x0100)
    bad += not one('LB',   0x10, 0x0101)      # 邻居必须是 0
    if bad:
        print('  上面有 %d 笔即使重传也没通过' % bad)

    #------------------------------------------------------------------
    # 长跑: 看重传到底能不能兜住, 以及重传分布长什么样
    #------------------------------------------------------------------
    N = 400
    print()
    print('=== 长跑: %d 笔 PING, 统计重传分布 ===' % N)
    hist = {}
    lost = 0
    samples = []
    t0 = time.time()
    for _ in range(N):
        ok, d, n, r, fails = xfer(0x00)
        hist[n] = hist.get(n, 0) + 1
        if not ok:
            lost += 1
            if len(samples) < 3:
                samples.append(fails)
    dt = time.time() - t0
    total_retry = sum((k - 1) * v for k, v in hist.items())

    print('  %d 笔 / %.1f s (%.2f ms/笔), 共重传 %d 次' % (N, dt, dt / N * 1e3, total_retry))
    for k in sorted(hist):
        print('    尝试 %2d 次 : %3d 笔' % (k, hist[k]))

    if lost:
        print()
        print('  [FAIL] %d 笔重传 %d 次仍未通过' % (lost, TRIES))
        for f in samples:
            print('    失败样本:')
            for (i, st, d, r) in f[:5]:
                print('       第%2d 次 status=%s data=%s raw=%s'
                      % (i, st, hex(d) if d is not None else '----',
                         r.hex() if r else '(无响应)'))
        return 1

    print()
    print('  [PASS] %d 笔全部最终通过 (重传把偶发单字节错误兜住了)' % N)
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    finally:
        s.close()
