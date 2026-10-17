#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""板上验证"内存加深"（data1-4 各 4K -> 8K）：

    python3 board-tests/board_memmap.py [--port /dev/ttyUSB2]

两段判定：
  [A] CPU 程序把 data1..data4 *整 2048 字* 填 (tag<<24)|i 再逐字读回
      —— 抓"深度还是 1024（高位被吞）"和"四台互相别名"。
  [B] CPU 停机后 DM 直接读同样地址、在每台末字做字节写、再确认 0xC000 起是空洞。
      这验证 DM 与 CPU 看到的是同一份内存，也验证 8K 顶端的字节使能。

⚠ 会覆盖 0x0 的上电程序（bootloader）；要回去就重新上电 / 重下比特流。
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

SRC = os.path.join(HERE, "board_memmap.c")
WORK = os.path.join(BUILD, "memmap.hex")
RES_ADDR = 0x3E00
NW = 22

MARK_START = 0x5A5A0001
MARK_DONE = 0xA5A50000
MARK_SENTINEL = 0xDEADDEAD

REG = [("data1", 0x4000), ("data2", 0x6000), ("data3", 0x8000), ("data4", 0xA000)]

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
    ap = argparse.ArgumentParser(description="板上验证 data1-4 的 8K 深度/译码")
    ap.add_argument("--port", default=None, help="DM 串口（默认按 by-id 自动找）")
    args = ap.parse_args()
    d = B.open_dbg(args.port)
    try:
        # ---------- 1. 编译 ----------
        print("\n[1] 编译")
        hexp = H.build_program(SRC, WORK)
        mem = H.load_hex(hexp)
        lo, img = H.image_bytes(mem)
        print("      镜像 %d 字节 @%08x" % (len(img), lo))

        # ---------- 2. 下载 ----------
        print("\n[2] 停机 + 下载")
        st, _, _ = d.halt()
        chk(st == H.ST_OK, "HALT -> %s" % H.st_name(st), H.st_name(st))
        for k in range(NW):
            for b in range(4):
                B.sb(d, RES_ADDR + 4 * k + b, 0xDE)  # 哨兵 0xDEADDEAD（每字节）
        cnt, sum16, tries, st = d.burst_w(lo, img)
        chk(st == H.ST_OK and cnt == len(img),
            "BURST_W 下载 count=%s status=%s 重传=%d"
            % (cnt, H.st_name(st), tries - 1))

        # ---------- 3. 跑 ----------
        print("\n[3] RESET 跑（整 32 KB 填+读，约 33 ms @27MHz）")
        d.reset()
        time.sleep(1.0)
        d.halt()

        # ---------- 4. 读结果块 ----------
        print("\n[4] 结果块 @%08x" % RES_ADDR)
        res = [B.rd32(d, RES_ADDR + 4 * k) for k in range(NW)]
        for k, v in enumerate(res):
            print("      RES[%2d] = 0x%08x  %d" % (k, v, v))

        print("\n[5] 判定：程序结果")
        if res[0] == MARK_SENTINEL:
            chk(False, "程序跑起来了", "还是哨兵 0xDEADDEAD")
            return finish()
        if res[0] == MARK_START:
            chk(False, "程序跑到结束", "0x5A5A0001 = 开始未结束")
            return finish()
        chk(res[0] == MARK_DONE, "程序跑完（标记 0x%08x）" % res[0])
        chk(res[1] == 0, "C 程序内部全部检查通过",
            "%d 条失败：首错 #%d 读 0x%08x 期望 0x%08x"
            % (res[1], res[2], res[3], res[4]))
        chk(res[2] == 0 and res[3] == 0 and res[4] == 0,
            "没有记录到失败样本（首错槽全 0）",
            "RES[2..4] = 0x%08x 0x%08x 0x%08x" % (res[2], res[3], res[4]))
        chk(res[21] == 4 * 2048, "参与校验字数 = 4x2048 = 8192", "实际 %d" % res[21])
        for i, (nm, _) in enumerate(REG):
            chk(res[5 + i] == 0, "%s 整 8K 逐字读回全对" % nm,
                "%d 字错" % res[5 + i])

        print("\n[6] 判定：各台首字 / 4K 交界 / 末字样本")
        for i, (nm, base) in enumerate(REG):
            exp0 = (i << 24) | 0
            expk = (i << 24) | 1024
            expn = (i << 24) | 2047
            chk(res[9 + i] == exp0, "%s[0]     = 0x%08x" % (nm, exp0),
                "读 0x%08x" % res[9 + i])
            chk(res[13 + i] == expk, "%s[1024]  = 0x%08x（4K 交界不是洞）" % (nm, expk),
                "读 0x%08x" % res[13 + i])
            chk(res[17 + i] == expn, "%s[2047]  = 0x%08x（末字）" % (nm, expn),
                "读 0x%08x" % res[17 + i])

        # ---------- 5. DM 侧交叉验证 ----------
        print("\n[7] DM 侧交叉验证（CPU 停着）")
        for i, (nm, base) in enumerate(REG):
            for off, idx in ((0, 0), (0x1000, 1024), (0x1FFC, 2047)):
                exp = (i << 24) | idx
                got = B.rd32(d, base + off)
                chk(got == exp, "DM rd32 %s+0x%04x = 0x%08x" % (nm, off, exp),
                    "读 0x%08x" % got)

        print("\n[8] DM 在每台末字做字节写（验 8K 顶端字节使能）")
        for i, (nm, base) in enumerate(REG):
            word_addr = base + 0x1FFC
            before = B.rd32(d, word_addr)
            exp_before = (i << 24) | 2047
            chk(before == exp_before, "%s 末字写前 = 0x%08x" % (nm, exp_before),
                "读 0x%08x" % before)
            stw = B.sb(d, base + 0x1FFF, 0x5A)       # 最高字节
            got = B.rd32(d, word_addr)
            exp = (0x5A << 24) | 2047
            chk(stw == H.ST_OK and got == exp,
                "%s 末字最高字节写 0x5A -> 0x%08x" % (nm, exp),
                "status=%s 读 0x%08x" % (H.st_name(stw), got))
            # 邻居字不能被带坏
            nb = B.rd32(d, word_addr - 4)
            chk(nb == ((i << 24) | 2046), "%s 邻居字未受扰动" % nm,
                "读 0x%08x" % nb)

        print("\n[9] DM BURST_W 到 data4 末字（流式写在 8K 顶端）")
        ref_d3 = B.rd32(d, 0x9FFC)      # 上一步已把 data3 末字改成 0x5A0007FF
        payload = bytes([0x11, 0x22, 0x33, 0x44])
        cnt, sum16, tries, st = d.burst_w(0xBFFC, payload)
        got = B.rd32(d, 0xBFFC)
        chk(st == H.ST_OK and cnt == 4 and got == 0x44332211,
            "BURST_W 4 字节到 0xBFFC -> 0x44332211",
            "status=%s cnt=%s 读 0x%08x" % (H.st_name(st), cnt, got))
        chk(B.rd32(d, 0x9FFC) == ref_d3,
            "data3 末字未被 0xBFFC 的写带偏（无跨台混叠）",
            "写前 0x%08x 写后 0x%08x" % (ref_d3, B.rd32(d, 0x9FFC)))

        print("\n[10] 译码边界：0xC000 起必须是空洞")
        for a in (0xC000, 0xCFFC, 0xDFFC):
            st, dat, _ = d.lb(a)
            chk(st == H.ST_BAD_ADDR, "LB 0x%08x -> BAD_ADDR" % a,
                "status=%s data=0x%02x" % (H.st_name(st), (dat or 0) & 0xFF))
        st, _, _ = d.lb(0x3FFC)
        chk(st == H.ST_OK, "LB 0x3FFC（block0 末字）-> OK", H.st_name(st))

    finally:
        try:
            d.ser.close()
        except Exception:
            pass
    return finish()


def finish():
    print("\n==== %d PASS / %d FAIL ====" % (n_ok, n_bad))
    return 0 if n_bad == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
