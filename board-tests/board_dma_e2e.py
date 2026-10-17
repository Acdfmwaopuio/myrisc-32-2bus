#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""板上跑仓库自带的 test-instr/autotest/dma_e2e.c（新内存图版：data1 0x4000 -> data4 0xA000）

    python3 board-tests/board_dma_e2e.py [--port /dev/ttyUSB2]

仿真里由 dma_e2e_tb.v 核对 8 个结果字；这里在板上用 DM 读同一份结果块，
判据逐条对齐 tb（A/B/C 三组 + 直接读 RAM 核对）。
结果块：0x1000 起 8 字；完成标志：0x0FFC == 0xC0DE。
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

SRC = os.path.join(ROOT, "test-instr", "autotest", "dma_e2e.c")
WORK = os.path.join(BUILD, "dma_e2e.hex")
RES_ADDR = 0x1000
DONE_ADDR = 0x0FFC
DONE_MAGIC = 0xC0DE
NCPY = 64
SRC0 = 0xA5A50000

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


def finish():
    print("\n==== %d PASS / %d FAIL ====" % (n_ok, n_bad))
    return 0 if n_bad == 0 else 1


def main():
    ap = argparse.ArgumentParser(description="板上跑 test-instr/autotest/dma_e2e.c")
    ap.add_argument("--port", default=None, help="DM 串口（默认按 by-id 自动找）")
    args = ap.parse_args()
    d = B.open_dbg(args.port)
    try:
        print("\n[1] 编译 test-instr/autotest/dma_e2e.c")
        hexp = H.build_program(SRC, WORK)
        mem = H.load_hex(hexp)
        lo, img = H.image_bytes(mem)
        print("      镜像 %d 字节 @%08x" % (len(img), lo))

        print("\n[2] 停机 + 下载")
        st, _, _ = d.halt()
        chk(st == H.ST_OK, "HALT -> %s" % H.st_name(st))
        # DMA STAT 的 done/err 是 W1C，且 CPU RESET **不复位外设**：上一支探针
        # 留下的 done=1 会让"违规后 STAT"多出一位（仿真从 0 开始，板上不是）。
        # 先写 0x06 清掉 done+err；PERR 的 valid 也顺手清掉（W1C bit15）。
        B.sb(d, 0xFFFFFC10, 0x06)
        B.sb(d, 0xFFFFFC24, 0x80)
        st, v = B.lb(d, 0xFFFFFC10)
        chk(st == H.ST_OK and v == 0, "DMA STAT 预清 0 -> 0x%02x" % (v or 0))
        for k in range(8):
            for b in range(4):
                B.sb(d, RES_ADDR + 4 * k + b, 0xDE)
        for b in range(4):
            B.sb(d, DONE_ADDR + b, 0xDE)
        cnt, sum16, tries, st = d.burst_w(lo, img)
        chk(st == H.ST_OK and cnt == len(img),
            "BURST_W 下载 count=%s status=%s 重传=%d"
            % (cnt, H.st_name(st), tries - 1))

        print("\n[3] RESET 跑")
        d.reset()
        time.sleep(1.0)
        d.halt()

        print("\n[4] 读结果块 @%08x + 完成标志 @%08x" % (RES_ADDR, DONE_ADDR))
        res = [B.rd32(d, RES_ADDR + 4 * k) for k in range(8)]
        names = ["A违规后STAT", "A_PERR", "A_data4[0]", "B正常后STAT",
                 "B轮询圈数", "比对失败字数", "data4[0]", "data4[63]"]
        for k, v in enumerate(res):
            print("      RES[%d] %-12s = 0x%08x  %d" % (k, names[k], v, v))
        magic = B.rd32(d, DONE_ADDR)
        print("      DONE @0x0FFC        = 0x%08x（期望 0x%04x）" % (magic, DONE_MAGIC))

        print("\n[5] 判定（对齐 dma_e2e_tb.v）")
        if magic != DONE_MAGIC:
            chk(False, "程序跑完（0x0FFC = 0xC0DE 完成标志）", "读 0x%08x" % magic)
            return finish()
        chk(True, "程序跑完（0x0FFC = 0xC0DE 完成标志）")

        st_a, perr, dst_a, st_b, spins, nbad, d0, d63 = res

        print("      -- A. 故意违规（不给所有权就启动）--")
        chk(st_a == 0x4, "STAT_a = 0x4（err=1, done=0, busy=0）", "读 0x%08x" % st_a)
        chk((perr >> 15) & 1 == 1, "PERR.valid=1", "PERR=0x%08x" % perr)
        chk(perr & 0xF == 1, "PERR 设备号 = 1 (data1)", "PERR=0x%08x" % perr)
        chk((perr >> 4) & 1 == 1, "PERR 标记违规方是 DMA", "PERR=0x%08x" % perr)
        chk((perr >> 5) & 1 == 0, "PERR 没标 CPU", "PERR=0x%08x" % perr)
        chk((perr >> 6) & 1 == 1, "PERR 标记是内存设备", "PERR=0x%08x" % perr)
        chk(dst_a == 0, "程序读到的 data4[0] 仍是 0", "读 0x%08x" % dst_a)

        print("      -- B. 正常搬运（OWN 交给 DMA）--")
        chk(st_b == 0x2, "STAT_b = 0x2（done=1, busy=0, err=0）", "读 0x%08x" % st_b)
        chk(nbad == 0, "程序自己的比对：0 个字不一致", "%d 字不一致" % nbad)
        chk(d0 == SRC0, "data4[0]  = 0x%08x" % SRC0, "读 0x%08x" % d0)
        chk(d63 == SRC0 + NCPY - 1, "data4[63] = 0x%08x" % (SRC0 + NCPY - 1),
            "读 0x%08x" % d63)

        print("      -- C. 等待期间 CPU 没有停摆 --")
        chk(spins > 3, "轮询圈数 > 3（实际 %d）" % spins)

        print("\n[6] 直接从 RAM 逐字比 data1 vs data4（DM 侧独立核对）")
        bad = 0
        for k in range(NCPY):
            a = B.rd32(d, 0x4000 + 4 * k)
            b = B.rd32(d, 0xA000 + 4 * k)
            if a != (SRC0 + k) or b != a:
                bad += 1
                if bad <= 3:
                    print("      %02d: data1=0x%08x data4=0x%08x 期望 0x%08x"
                          % (k, a, b, SRC0 + k))
        chk(bad == 0, "64 个字逐字一致，且源就是 CPU 填的那个序列",
            "%d 个字错" % bad)

        # data4 在 8K 顶端方向也不能被这 64 字的搬运带偏：看看 0xA100 起
        print("      data4 搬运区之外的邻居 0xA100 = 0x%08x（不参与判定）"
              % B.rd32(d, 0xA100))
    finally:
        try:
            d.ser.close()
        except Exception:
            pass
    return finish()


if __name__ == "__main__":
    sys.exit(main())
