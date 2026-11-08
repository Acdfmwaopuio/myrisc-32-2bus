#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""DMA -> UART TX：**DMA 直接灌 uart_dev 的发送口**，能不能用？

    python3 tops/dbg/dma_uart_check.py            # 默认 /dev/ttyUSB1

它做什么
--------
下载 `tops/dbg/prog/dma_uart_tx.s`（需要**已综合含 uart_dev/DMA 的比特流**），
然后跑三种情形，用程序自己的定时器量"线上到底发出去了多少字节"：

    A 整块 1024 字节  : len=1024, chunk=0   -> 应全部上线
    B 整块 4000 字节  : len=4000, chunk=0   -> **会丢**（FIFO 只有 2047）
    C 分块 2×2000     : len=4000, chunk=2000，块间等 tx_empty -> 应全部上线

一帧 = 10*(DIV+1) = 2340 拍（DIV=233, 27MHz -> 115200），所以
"折算上线字节数" = total_cycles / 2340。

为什么值得单独测
----------------
DMA 是通用总线主机，"能不能搬串口"是**所有权**（OWN[6]）问题，"搬得对不对"
是**节拍**问题（doc/dma-design.md §7.9）。DMA 目前没有 DREQ/pace 输入，
全速搬（~6 拍/字），而 uart_dev 的 TX FIFO 满时**静默丢弃**写入 ——
所以"直接连"只在整块 ≤ FIFO 深度时成立。本脚本就是量这个边界。

不需要把用户 UART（pin 73/74）接出来：字节走到芯片内部的发送器就算数，
结果全部通过调试口读 RAM 拿回。

判据
----
* marker/CNT/DMA STAT/PERR 必须正常（PERR=0，done=1，err=0）；
* A、C：折算字节数 ≈ len（±0.5%）；
* B：折算字节数明显小于 len（实测 ≈ 2067），即"超出 FIFO 的部分静静丢了"。
"""

import argparse
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import dbg_host as H                      # noqa: E402

CLK   = 27_000_000
FRAME = 10 * (233 + 1)                    # DIV=233 -> 2340 拍/帧
PROG  = os.path.join(HERE, "prog", "dma_uart_tx.s")

CASES = [
    # name,                len,  chunk, expect
    ("A 整块 1024（<FIFO）", 1024, 0,    "full"),
    ("B 整块 4000（>FIFO）", 4000, 0,    "loss"),
    ("C 分块 2×2000",        4000, 2000, "full"),
]


def main():
    ap = argparse.ArgumentParser(
        description="DMA -> UART TX 可行性测试（对比整块 / 超 FIFO / 分块）",
        formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", default="/dev/ttyUSB1")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--tries", type=int, default=5)
    ap.add_argument("-v", "--verbose", action="store_true")
    args = ap.parse_args()

    tmp_hex = os.path.join(HERE, "build", "dma_uart_tx.hex")
    os.makedirs(os.path.dirname(tmp_hex), exist_ok=True)
    H.assemble(PROG, tmp_hex)
    memory = H.load_hex(tmp_hex)
    lo, payload = H.image_bytes(memory)

    d = H.Dbg(args.port, args.baud, args.tries, args.verbose)
    d.drain(0.3)
    st, dat, _ = d.ping()
    if st != H.ST_OK:
        sys.exit("PING 失败：%s（板子里是 dbg 比特流吗？）" % H.st_name(st))
    print("PING OK（%s）" % args.port)
    print("程序 %d 字节；%d 字节/块是 FIFO 的硬边界" % (len(payload), 2047))

    npass = nfail = 0

    def chk(name, cond, note):
        nonlocal npass, nfail
        if cond:
            npass += 1
            print("  PASS  %-12s %s" % (name, note))
        else:
            nfail += 1
            print("  FAIL  %-12s %s" % (name, note))

    for title, nbytes, chunk, expect in CASES:
        print("\n== %s ==" % title)
        st, _, _ = d.halt()
        if st != H.ST_OK:
            sys.exit("HALT 失败：%s" % H.st_name(st))
        c, s16, _, stt = d.burst_w(lo, payload)
        if st != H.ST_OK or c != len(payload):
            sys.exit("程序下载失败：%s" % H.st_name(stt))
        d.burst_w(0x3F0, nbytes.to_bytes(4, "little") + chunk.to_bytes(4, "little"))
        d.burst_w(0x300, b"\x00" * 40)

        # 预计总时长 = 字节数 × 帧长；程序自己用定时器量，主机这边只要"等够久"。
        # ⚠ 中途不能 HALT/读内存：定时器随 SoC 时钟一直数，但 CPU 被停住会让
        #   程序自己的"等 tx_empty"变慢、量出来的拍数不准。
        wire_s = nbytes * FRAME / CLK
        sleep_s = wire_s * 2.0 + 0.25
        d.reset()
        time.sleep(sleep_s)
        st, _, _ = d.halt()
        if st != H.ST_OK:
            sys.exit("HALT 失败：%s" % H.st_name(st))

        st, body = d.burst_r(0x300, 40)
        if st != H.ST_OK or len(body) != 40:
            sys.exit("读结果块失败：%s" % H.st_name(st))
        v = [int.from_bytes(body[4*i:4*i+4], "little") for i in range(10)]
        cnt, dmastat, dma_cyc, drain, total, stat, marker, perr, len_rb, chunk_rb = v

        done = (dmastat >> 1) & 1
        err = (dmastat >> 2) & 1
        perr_valid = (perr >> 15) & 1
        implied = total / FRAME
        exp_cnt = (chunk - 1) if chunk else (nbytes - 1)

        print("  CNT=%d(期望 %d) DMA_STAT=0x%X(done=%d,err=%d) PERR=0x%X 回读参数 len=%d chunk=%d"
              % (cnt, exp_cnt, dmastat, done, err, perr, len_rb, chunk_rb))
        print("  DMA 搬 %.0f us | 等排空 %.0f us | 总计 %.0f us"
              % (dma_cyc/CLK*1e6, drain/CLK*1e6, total/CLK*1e6))
        print("  折算上线 %.0f 字节 / 期望 %d；结束 STAT=0x%X(tx_empty=%d)"
              % (implied, nbytes, stat, (stat >> 5) & 1))

        chk("marker", marker == 0x5A5A, "程序跑完了（0x5A5A）")
        chk("dma-done", done == 1 and err == 0, "DMA done=1 / err=0")
        chk("perr", not perr_valid, "总线无违规（PERR.valid=0）")
        chk("params", len_rb == nbytes and chunk_rb == chunk, "参数回读一致")
        chk("cnt", cnt == exp_cnt, "DMA 传输次数 = %d" % exp_cnt)
        if expect == "full":
            tol = max(2, nbytes // 200)
            chk("delivered", abs(implied - nbytes) <= tol,
                "折算 %.0f ≈ %d（全部上线）" % (implied, nbytes))
        else:
            chk("overflow", implied <= nbytes - 512,
                "折算 %.0f < %d：超出 FIFO 的字节被静默丢弃" % (implied, nbytes))
            chk("filled", implied >= 1900,
                "至少把 FIFO 灌满了（%.0f ≥ 1900）" % implied)

    print("\nDMA_UART SUMMARY: %d PASS, %d FAIL" % (npass, nfail))
    print("DMA_UART RESULT: %s" % ("PASS" if nfail == 0 else "FAIL"))
    return 0 if nfail == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
