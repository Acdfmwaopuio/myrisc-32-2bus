#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""板测：16 源中断控制器 + UART 收/发水位中断（2026-11 中断改造）

    python3 tops/dbg/intr16_check.py                 # 默认 /dev/ttyUSB1
    python3 tops/dbg/intr16_check.py --wait 1.5 -v   # 程序跑得慢就加 --wait

下载 `prog/intr16_board.s` 到 RAM，RESET 让它跑，HALT 后从 0x300 读回结果块
逐项判定（程序自己测 MMIO —— DM 的 RAM_LIMIT=0x8000，够不到 0xFFFF_Fxxx）。

前提
----
  1. 板子里是**这次新综合的比特流**（16 源 intr_ctrl + uart_dev 的 +0x18/
     +0x1C 水位寄存器）。老比特流会在 `id_none` / `txwmk_rst` 上直接暴露；
  2. 用户串口 **pin73(tx) <-> pin74(rx) 回环接线**（irq5 那条链要 TX 真发出去
     才会排空；DIV=1000 让排空发生在配置之后）；
  3. 调试口能 PING 通。

判据（全部是确定值）
--------------------
  A. intr_ctrl 是 16 源：无挂起 0x10 读回 15；向量表 index 0/15 可写回；
     index 16（0x60）越界写被忽略（读 0，且不串到 0x5C）。
  B. UART 水位：TXWMK/RXWMK 复位 2047；写 1535/1 能读回；恢复后
     STAT[7:6] = tx_wmk 1 / rx_wmk 0。
  C. 固定优先级（探针 ISR 记录真实 INTR_ID）：irq4|irq6 → 4；irq2|irq9 → 2。
  D. 真中断：TX 排空 → irq5（上跳沿）→ ISR@0x400 → W1C → iret；
     ISR 只进 1 次、证据值 0x1234、返回后挂起位为 0、0x10 读回 15。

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

PROG      = os.path.join(HERE, "prog", "intr16_board.s")
RES_BASE  = 0x300
RES_WORDS = 21                            # +0x00..+0x50
RES_BYTES = RES_WORDS * 4

# 结果块字段（按偏移顺序）
FIELDS = [
    "id_none",      "vec0",         "vec15_w",      "oob60_r",
    "vec15_after",  "isr_en_rst",   "irqs_clean",   "txwmk_rst",
    "rxwmk_rst",    "txwmk_rw",     "rxwmk_rw",     "stat_wmk",
    "probe_id1",    "probe_cnt",    "probe_id2",
    "txempty_seen", "tx_isr_cnt",   "tx_isr_val",   "irqs_after",
    "id_after",     "marker",
]


def main():
    ap = argparse.ArgumentParser(
        description="16 源中断控制器 + UART 水位中断板测",
        formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", default="/dev/ttyUSB1")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--tries", type=int, default=10)
    ap.add_argument("--wait", type=float, default=1.5,
                    help="RESET 后等程序跑完的秒数，默认 1.5")
    ap.add_argument("-v", "--verbose", action="store_true")
    args = ap.parse_args()

    tmp_hex = os.path.join(HERE, "build", "intr16_board.hex")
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
             for i in range(RES_WORDS)]
        if v[FIELDS.index("marker")] == 0x5A5A:
            break
        print("  [重试] marker=0x%X，程序还没跑完，续跑 %.1fs"
              % (v[FIELDS.index("marker")], args.wait))

    npass = nfail = 0

    def chk(name, cond, note):
        nonlocal npass, nfail
        if cond:
            npass += 1
            print("  PASS  %-14s %s" % (name, note))
        else:
            nfail += 1
            print("  FAIL  %-14s %s" % (name, note))

    print("\n  结果块：")
    for i, n in enumerate(FIELDS):
        print("    +0x%02X  %-13s = %10d (0x%08X)" % (4 * i, n, v[i], v[i]))

    g = lambda name: v[FIELDS.index(name)]

    print("\n  ── A) intr_ctrl 是 16 源 ──")
    chk("id_none", g("id_none") == 15,
        "无挂起时 INTR_ID = %d（期望 15 = IRQ_NONE）" % g("id_none"))
    chk("vec0", g("vec0") == 0x1111,
        "isr_addr[0](0x20) 读写回环 = 0x%X" % g("vec0"))
    chk("vec15_w", g("vec15_w") == 0x2222,
        "isr_addr[15](0x5C) 读写回环 = 0x%X（16 源才有这一格）" % g("vec15_w"))
    chk("oob60_r", g("oob60_r") == 0,
        "越界 0x60（index 16）读回 = 0x%X（期望 0）" % g("oob60_r"))
    chk("vec15_after", g("vec15_after") == 0x2222,
        "越界写后 isr_addr[15] 仍 = 0x%X（没串位）" % g("vec15_after"))
    chk("isr_en_rst", g("isr_en_rst") == 0,
        "复位后 isr_en = 0x%X" % g("isr_en_rst"))
    chk("irqs_clean", g("irqs_clean") == 0,
        "清场后挂起位 = 0x%X" % g("irqs_clean"))

    print("\n  ── B) UART 水位寄存器 ──")
    chk("txwmk_rst", g("txwmk_rst") == 2047,
        "TXWMK 复位 = %d（期望 2047 = 排空）" % g("txwmk_rst"))
    chk("rxwmk_rst", g("rxwmk_rst") == 2047,
        "RXWMK 复位 = %d（期望 2047 = 收满）" % g("rxwmk_rst"))
    chk("txwmk_rw", g("txwmk_rw") == 1535,
        "写 TXWMK=1535，读回 = %d" % g("txwmk_rw"))
    chk("rxwmk_rw", g("rxwmk_rw") == 1,
        "写 RXWMK=1，读回 = %d" % g("rxwmk_rw"))
    sw = g("stat_wmk")
    chk("stat_wmk", (sw & 0xC0) == 0x40,
        "STAT[7:6]：tx_wmk=%d rx_wmk=%d（STAT=0x%X，期望 tx=1 rx=0）"
        % ((sw >> 6) & 1, (sw >> 7) & 1, sw))

    print("\n  ── C) 固定优先级（真进探针 ISR）──")
    chk("probe_cnt", g("probe_cnt") == 2,
        "探针 ISR 进入次数 = %d（期望 2：两次软件置挂起各进一次）"
        % g("probe_cnt"))
    chk("probe_id1", g("probe_id1") == 4,
        "irq4|irq6 同挂起 → 进入时 INTR_ID = %d（期望 4，号小者优先）"
        % g("probe_id1"))
    chk("probe_id2", g("probe_id2") == 2,
        "irq2|irq9 同挂起 → 进入时 INTR_ID = %d（期望 2）" % g("probe_id2"))

    print("\n  ── D) 真中断：TX 排空 → irq5 → ISR → iret ──")
    chk("txempty_seen", g("txempty_seen") == 1,
        "主程序看到过 tx_empty（TX 真的发出去了）")
    chk("tx_isr_cnt", g("tx_isr_cnt") == 1,
        "ISR 进入次数 = %d（期望 1：上跳沿只触发一次）" % g("tx_isr_cnt"))
    chk("tx_isr_val", g("tx_isr_val") == 0x1234,
        "ISR 证据字 = 0x%X（期望 0x1234）" % g("tx_isr_val"))
    chk("irqs_after", g("irqs_after") == 0,
        "iret 返回后挂起位 = 0x%X（ISR 里 W1C 生效）" % g("irqs_after"))
    chk("id_after", g("id_after") == 15,
        "返回后 INTR_ID = %d（期望 15）" % g("id_after"))

    marker = g("marker")
    chk("marker", marker == 0x5A5A, "程序跑完了（0x5A5A）")

    print("\nINTR16 SUMMARY: %d PASS, %d FAIL" % (npass, nfail))
    print("INTR16 RESULT: %s" % ("PASS" if nfail == 0 else "FAIL"))
    if nfail:
        print("提示：id_none != 15 或 txwmk_rst != 2047 → 比特流不是这次新综合的；")
        print("      txempty_seen=0 且 tx_isr_cnt=0 → 先查 pin73<->pin74 回环接线。")
    return 0 if nfail == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
