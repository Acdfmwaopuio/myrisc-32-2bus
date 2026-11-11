#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""板测：uart_dev 的 FIFO 容量/剩余容量寄存器（+0x0C / +0x10 / +0x14）

    python3 tops/dbg/uart_fifo_cap_check.py            # 默认 /dev/ttyUSB1
    python3 tops/dbg/uart_fifo_cap_check.py --wait 2   # 程序跑得比预期慢就加长

下载 `prog/uart_fifo_cap.s` 到 RAM，RESET 让它跑，HALT 后从 0x300 读回结果
块逐项判定。

前提（缺一不可）
----------------
  1. 板子跑的是**带 uart_dev 的新比特流**（`-D USE_USART`，且含 2026-11 加的
     TXREM/RXREM/FICAP —— 老比特流这三个偏移读回 0，本脚本会直接判 FAIL 并
     提示"比特流可能不是新的"）；
  2. 用户串口 **pin73(tx) <-> pin74(rx) 回环接线**：程序发出去的字节自己收回，
     RXREM/RXREM 才能被确定性地驱动；
  3. 调试口 /dev/ttyUSB1 能 PING 通（板载 BL616 在透传模式，不是它自己的 shell）。

判据（全部是确定值，不是"大概"）
--------------------------------
  FICAP = 2047；空 FIFO 时 TXREM = RXREM = 2047；
  RX 灌满（发 2111 字节 > 2047）后 RXREM = 0，读空 2047 个后回 2047；
  DIV=1000 时写 8 个字节 -> TXREM = 2040（第 1 个已被弹进移位寄存器）；
  等 8 个字节环回 -> RXREM = 2039，读掉 -> 2047；
  TX 灌满（DIV=1000）-> TXREM = 0，此时 STAT.tx_ready = 0。

返回码：0 = 全 PASS；1 = 有 FAIL。
"""

import argparse
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import dbg_host as H                      # noqa: E402

PROG      = os.path.join(HERE, "prog", "uart_fifo_cap.s")
RES_BASE  = 0x300
RES_WORDS = 15                            # 0x00..0x38 共 15 个字
RES_BYTES = RES_WORDS * 4                 # 15 个字 = 0x00..0x38

CAP = 2047                                # 可用容量：11 位指针 + 2048 深存储

# 结果块字段名（按偏移顺序）
FIELDS = [
    "FICAP",        "TXREM_idle",  "RXREM_idle",
    "RXREM_rxfull", "TXREM_drain", "RXREM_drained",
    "TXREM_8bytes", "RXREM_8loop", "RXREM_drain8",
    "TXREM_drain2", "TXREM_txfull", "FICAP2",
    "marker", "STAT_txfull", "RXREM_baseline",
]


def main():
    ap = argparse.ArgumentParser(
        description="uart_dev FIFO 容量/剩余容量寄存器板测（需要用户串口回环）",
        formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", default="/dev/ttyUSB1")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--tries", type=int, default=10)
    ap.add_argument("--wait", type=float, default=1.5,
                    help="RESET 后等程序跑完的秒数，默认 1.5")
    ap.add_argument("-v", "--verbose", action="store_true")
    args = ap.parse_args()

    tmp_hex = os.path.join(HERE, "build", "uart_fifo_cap.hex")
    os.makedirs(os.path.dirname(tmp_hex), exist_ok=True)
    H.assemble(PROG, tmp_hex)
    memory = H.load_hex(tmp_hex)
    lo, payload = H.image_bytes(memory)
    print("程序 %d 字节 @0x%04x；结果块 @0x%03x" % (len(payload), lo, RES_BASE))

    d = H.Dbg(args.port, args.baud, args.tries, args.verbose)
    d.drain(0.3)
    st, dat, _ = d.ping()
    if st != H.ST_OK or dat != H.PING_MAGIC:
        sys.exit("PING 失败（%s）。先确认板子里是 dbg 比特流、"
                 "BL616 不在它自己的控制台里。" % H.st_name(st))
    print("PING OK（%s）" % args.port)

    st, _, _ = d.halt()
    if st != H.ST_OK:
        sys.exit("HALT 失败：%s" % H.st_name(st))
    c, s16, _, stt = d.burst_w(lo, payload)
    if stt != H.ST_OK or c != len(payload):
        sys.exit("程序下载失败：%s（%d/%d 字节）" % (H.st_name(stt), c, len(payload)))
    d.burst_w(RES_BASE, b"\x00" * RES_BYTES)

    # 跑。⚠ 程序里有等待（发 2111 字节 @ 115200 ≈ 183ms + 两段慢波特率事务），
    #   跑完前不能 HALT 读内存 —— 因此给足时间；marker 没置上就续跑再等。
    v = None
    for attempt in range(3):
        if attempt == 0:
            d.reset()
        else:
            d.resume()
        time.sleep(args.wait)
        st, _, _ = d.halt()
        if st != H.ST_OK:
            sys.exit("HALT 失败：%s" % H.st_name(st))
        st, body = d.burst_r(RES_BASE, RES_BYTES)
        if st != H.ST_OK or len(body) != RES_BYTES:
            sys.exit("读结果块失败：%s" % H.st_name(st))
        v = [int.from_bytes(body[4 * i:4 * i + 4], "little")
             for i in range(RES_BYTES // 4)]
        if v[12] == 0x5A5A:
            break
        print("  [重试] marker=0x%X，程序还没跑完，续跑 %.1fs"
              % (v[12], args.wait))

    npass = nfail = 0

    def chk(name, cond, note):
        nonlocal npass, nfail
        if cond:
            npass += 1
            print("  PASS  %-14s %s" % (name, note))
        else:
            nfail += 1
            print("  FAIL  %-14s %s" % (name, note))

    names = FIELDS
    print("\n  结果块：")
    for i, n in enumerate(names):
        print("    +0x%02X  %-13s = %6d (0x%03X)" % (4 * i, n, v[i], v[i]))

    marker = v[12]
    if marker != 0x5A5A:
        print("\n  !! 程序没跑完（marker=0x%X）。先加 --wait 重跑；"
              "仍不行就查用户串口是否回环接线（pin73<->pin74）。" % marker)
    chk("marker", marker == 0x5A5A, "程序跑完了（0x5A5A）")

    chk("ficap", v[0] == CAP, "FICAP = %d（2047，不是 2048）" % CAP)
    chk("txrem_idle", v[1] == CAP,
        "空 FIFO 时 TXREM = %d（'还能再写几个'）" % CAP)
    chk("rxrem_idle", v[2] == CAP, "空 FIFO 时 RXREM = %d" % CAP)
    chk("rxrem_full", v[3] == 0,
        "RX 灌满（发 2111 > 2047 字节）后 RXREM = 0（%d）" % v[3])
    chk("txrem_drain", v[4] == CAP,
        "TX 全发完后 TXREM 回到 2047（%d）" % v[4])
    chk("rxrem_drained", v[5] == CAP,
        "RX 读空 2047 个后 RXREM = 2047（%d）" % v[5])
    chk("txrem_8bytes", v[6] == CAP - 7,
        "DIV=1000 写 8 个字节：第 1 个已弹出 -> TXREM = 2040（%d）" % v[6])
    chk("rxrem_8loop", v[7] == CAP - 8,
        "8 个字节环回后 RXREM = 2039（%d）" % v[7])
    chk("rxrem_drain8", v[8] == CAP,
        "读掉 8 个后 RXREM 回到 2047（%d）" % v[8])
    chk("txrem_drain2", v[9] == CAP, "再等一次排空后 TXREM = 2047（%d）" % v[9])
    chk("txrem_full", v[10] == 0, "TX 灌满后 TXREM = 0（%d）" % v[10])
    chk("stat_full", (v[13] & 1) == 0,
        "灌满时 STAT.tx_ready = 0（STAT=0x%X）" % v[13])
    chk("ficap2", v[11] == CAP, "FICAP 再读仍是 2047（%d）" % v[11])
    print("  （诊断：清场前 RXREM = %d，即进来时 RX FIFO 里已有 %d 字节）"
          % (v[14], CAP - v[14]))

    print("\nUART_FIFO_CAP SUMMARY: %d PASS, %d FAIL" % (npass, nfail))
    print("UART_FIFO_CAP RESULT: %s" % ("PASS" if nfail == 0 else "FAIL"))
    return 0 if nfail == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
