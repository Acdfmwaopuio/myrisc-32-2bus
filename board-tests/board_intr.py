#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""板上验证 intr_ctrl/iret 通路（针对 isr_entry 打拍那一版比特流）

    python3 board-tests/board_intr.py [--port /dev/ttyUSB2]

程序 board_intr.asm 自包含：用 intr_ctrl 的"软触发"（写 0x10 置 irqs）
制造 9 次中断，9 组固定地址的"触发 -> 标记写入"：
    iret 返回地址只要错 ±4，日志就会出现缺号/重号（抓 iret 返回）；
    ISR 用 MMIO 0x3E0 读回被中断的 PC，必须精确 = 0x104+16*i
    （抓 iret_capture 是否同拍、以及入口向量 isr_entry 是否取到正确值）。

结果区（都在 block0 里；旧图 0x7F00 是 0x3F00 的别名，新图 0x7F00 已是 data2，别用）：
    0x0300..0x0327  日志 9 个字 + 结束符 0x7FF
    0x3F00          中断次数
    0x3F04+4*i      第 i 次 ISR 读到的 iret_addr
    0x3F2C          完成标记 0x5A5A

⚠ 会覆盖 0x0 的上电程序（bootloader）；要回去就重新上电/重下比特流。
"""
import argparse
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, os.path.join(ROOT, "devices", "sdram"))
sys.path.insert(0, os.path.join(ROOT, "tops", "dbg"))
import board_dbg as B
import dbg_host as H

BUILD = "/tmp/myrisc-board-tests"      # .hex/.asm/.ssa 等中间产物都放这（不入库）
os.makedirs(BUILD, exist_ok=True)

SRC = os.path.join(HERE, "board_intr.asm")
WORK = os.path.join(BUILD, "intr.hex")
LOG_BASE = 0x300
CNT_ADDR = 0x3F00
REC_ADDR = 0x3F04
DONE_ADDR = 0x3F2C
DONE_VAL = 0x5A5A
N = 9
EXP_IRET = [0x104 + 16 * i for i in range(N)]

n_ok = 0
n_bad = 0


def chk(cond, msg, detail=""):
    global n_ok, n_bad
    if cond:
        n_ok += 1
        print("  ok   %s" % msg)
    else:
        n_bad += 1
        print("  FAIL %s   %s" % (msg, detail))
    return cond


def main():
    ap = argparse.ArgumentParser(description="板上验证 intr_ctrl / iret 通路")
    ap.add_argument("--port", default=None, help="DM 串口（默认按 by-id 自动找）")
    args = ap.parse_args()
    d = B.open_dbg(args.port)
    try:
        # ---- 1. 汇编 ----
        print("\n[1] 汇编 board_intr.asm")
        hexp = H.assemble(SRC, WORK)
        mem = H.load_hex(hexp)
        lo, img = H.image_bytes(mem)
        print("      镜像 %d 字节 @%08x（含 .org 空洞）" % (len(img), lo))

        # ---- 2. 停机 + 清结果区 + 下载 ----
        print("\n[2] 停机 + 下载")
        st, _, _ = d.halt()
        chk(st == H.ST_OK, "HALT -> %s" % H.st_name(st))
        for k in range(4):                     # 完成标记先放哨兵
            B.sb(d, DONE_ADDR + k, 0xA5)
        for k in range(4):                     # 次数先清零（RAM 不随 RESET 复位）
            B.sb(d, CNT_ADDR + k, 0x00)
        cnt, sum16, tries, st = d.burst_w(lo, img)
        chk(st == H.ST_OK and cnt == len(img),
            "BURST_W 下载 count=%s status=%s 重传=%d"
            % (cnt, H.st_name(st), tries - 1))

        # ---- 3. 跑 ----
        print("\n[3] RESET 跑")
        d.reset()
        time.sleep(0.5)
        d.halt()

        # ---- 4. 读结果 ----
        print("\n[4] 结果区")
        done = B.rd32(d, DONE_ADDR)
        ncnt = B.rd32(d, CNT_ADDR)
        recs = [B.rd32(d, REC_ADDR + 4 * k) for k in range(N)]
        logw = [B.rd32(d, LOG_BASE + 4 * k) for k in range(N + 1)]
        print("      完成标记 @0x3F2C = 0x%08x（期望 0x%04x）" % (done, DONE_VAL))
        print("      中断次数 @0x3F00 = %d（期望 %d）" % (ncnt, N))
        print("      iret_addr 记录 = %s" % (["0x%03x" % v for v in recs],))
        print("      期望            = %s" % (["0x%03x" % v for v in EXP_IRET],))
        print("      日志            = %s%s%s"
              % ([v for v in logw[:N]], " + 结束符" if logw[N] == 0x7FF else "",
                 "0x%03x" % logw[N]))

        # ---- 5. 判定 ----
        print("\n[5] 判定")
        if not chk(done == DONE_VAL,
                   "程序跑到结束（完成标记 0x%04x）" % DONE_VAL,
                   "实际 0x%08x（0xA5A5A5A5=根本没跑）" % done):
            print("      ⚠ 板子上可能还是旧比特流/程序没跑起来")
        chk(ncnt == N, "9 次中断都进入了 ISR（入口向量 isr_entry 正确）",
            "实际 %d 次" % ncnt)
        chk(logw[:N] == list(range(1, N + 1)),
            "日志恰为 1..9，每号一次（iret 返回地址精确，没跳过/重跑）",
            "实际 %s" % ([v for v in logw[:N]],))
        chk(logw[N] == 0x7FF, "日志结束符 0x7FF", "实际 0x%08x" % logw[N])
        chk(recs == EXP_IRET,
            "ISR 读回的 iret_addr 精确 = 0x104+16*i（捕获同一拍、没差 4 字节）",
            "实际 %s" % (["0x%03x" % v for v in recs],))
    finally:
        try:
            d.halt()
        except Exception:
            pass
        try:
            d.ser.close()
        except Exception:
            pass

    print("\nCPU 现在停着，0x0 里是刚下载的中断测试程序。"
          "要回到 bootloader：重新上电 / 重下比特流。")
    return finish()


def finish():
    print("\n==== %d PASS / %d FAIL ====" % (n_ok, n_bad))
    return 1 if n_bad else 0


if __name__ == "__main__":
    sys.exit(main())
