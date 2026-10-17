#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""板上验证 dma_ctrl 的 +0x1C CNT（已完成传输次数）

    python3 board-tests/board_dma_cnt.py [--port /dev/ttyUSB2]

流程与 devices/sdram/board_cpu_test.py 一致：编译 -> HALT -> 下载到 0x0 ->
RESET 跑 -> HALT -> 用 rd32 读 0x9F00 起 24 个字判定。

源/目标是 data1(0x4000) -> data2(0x6000)，**跨两台设备**；结果块放 data3(0x9F00)
—— T3 采样期间 data1/data2 都归 DMA，CPU 只有 data3 写得进去（旧图的 0x7F00
在新图里是 data2，不能再当结果块）。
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

SRC = os.path.join(HERE, "board_dma_cnt.c")
WORK = os.path.join(BUILD, "dma_cnt.hex")
RES_ADDR = 0x9F00
NW = 24

MARK_START = 0x5A5A0001
MARK_DONE = 0xA5A50000
MARK_SENTINEL = 0xDEADDEAD

NAMES = ["标记", "失败条数", "首错编号", "首错读回", "首错期望",
         "T1 LEN=8 的 CNT", "T2 LEN=0 后的 CNT",
         "样本[0]", "样本[1]", "样本[2]", "样本[3]",
         "样本[4]", "样本[5]", "样本[6]", "样本[7]",
         "T3 中止时 CNT", "T4 续跑结束 CNT", "T4 数据错字数",
         "T5 写前", "T5 写后", "PERR 初值", "PERR 终值",
         "已跑拍数", "结束时 STAT"]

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
    ap = argparse.ArgumentParser(description="板上验证 DMA CNT（+0x1C）")
    ap.add_argument("--port", default=None, help="DM 串口（默认按 by-id 自动找）")
    args = ap.parse_args()
    d = B.open_dbg(args.port)
    try:
        # ---- 1. 编译 ----
        print("\n[1] 编译 + 检查没有乘除法")
        hexp = H.build_program(SRC, WORK)
        asm = hexp + ".asm"
        if os.path.exists(asm):
            import re
            hits = sorted(set(re.findall(r"^\s*(mul\w*|div\w*|rem\w*)\s",
                                         open(asm).read(), re.M)))
            chk(not hits, "生成的汇编里没有 mul/div/rem", "出现 %s" % hits)
        else:
            print("      （没有 .asm 可查，跳过乘除法检查）")
        mem = H.load_hex(hexp)
        lo, img = H.image_bytes(mem)
        print("      镜像 %d 字节 @%08x" % (len(img), lo))

        # ---- 2. 下载 ----
        print("\n[2] 停机 + 下载")
        st, _, _ = d.halt()
        chk(st == H.ST_OK, "HALT -> %s" % H.st_name(st))
        for k in range(4):
            B.sb(d, RES_ADDR + k, 0xDE)          # 哨兵 0xDEADDEAD
        cnt, sum16, tries, st = d.burst_w(lo, img)
        chk(st == H.ST_OK and cnt == len(img),
            "BURST_W 下载 count=%s status=%s 重传=%d"
            % (cnt, H.st_name(st), tries - 1))

        # ---- 3. 跑 ----
        print("\n[3] RESET 跑")
        d.reset()
        time.sleep(1.0)
        d.halt()

        # ---- 4. 读结果块 ----
        print("\n[4] 结果块 @%08x" % RES_ADDR)
        res = [B.rd32(d, RES_ADDR + 4 * k) for k in range(NW)]
        for k, nm in enumerate(NAMES):
            print("      RES[%2d] %-18s = 0x%08x  %d" % (k, nm, res[k], res[k]))

        # ---- 5. 判定 ----
        print("\n[5] 判定")
        if res[0] == MARK_SENTINEL:
            chk(False, "程序跑起来了", "还是哨兵 0xDEADDEAD")
            return finish()
        if res[0] == MARK_START:
            chk(False, "程序跑到结束", "0x5A5A0001 = 开始未结束（卡在某个等待里？）")
            return finish()
        chk(res[0] == MARK_DONE, "程序跑完（标记 0x%08x）" % res[0])

        chk(res[1] == 0, "C 程序内部全部检查通过",
            "%d 条失败：首错 #%d 读 0x%08x 期望 0x%08x"
            % (res[1], res[2], res[3], res[4]))

        chk(res[5] == 7, "T1 LEN=8 全搬完 -> CNT=7（末笔不自增）", "实际 %d" % res[5])

        chk(res[6] == 0, "T2 LEN=0 空搬运把 CNT 清零（期望 0）", "实际 %d" % res[6])
        if res[6] == 7:
            print("      ⚠ CNT=7 说明板子上还是**旧比特流**（dma_ctrl.v 修复未生效），")
            print("        重新综合并烧写后再跑本脚本。")

        samples = res[7:15]
        print("      T3 运行期样本 = %s" % (samples,))
        chk(all(0 < v < 1000 for v in samples),
            "T3 8 个样本都落在 (0,1000)：运行中确实能读到进度",
            "样本 %s" % (samples,))
        chk(all(samples[i + 1] >= samples[i] for i in range(7)),
            "T3 样本单调不减", "样本 %s" % (samples,))
        inc = sum(1 for i in range(7) if samples[i + 1] > samples[i])
        chk(inc >= 3, "T3 至少 3 次观测到增长（CNT 真的在动）", "只有 %d 次" % inc)

        chk(0 < res[15] < 900, "T3 中止时 CNT 停在中途（留了足够余量续跑）",
            "实际 %d" % res[15])
        exp = 1000 - res[15] - 1
        chk(res[16] == exp,
            "T4 按 CNT 续跑后结束值 = 1000-%d-1 = %d" % (res[15], exp),
            "实际 %d" % res[16])
        chk(res[17] == 0, "T4 续跑后 1000 个字全部正确（含被重复写的那个）",
            "%d 个字错" % res[17])

        chk(res[18] == res[19], "T5 写 +0x1C 被忽略（写前 %d 写后 %d）"
            % (res[18], res[19]))

        chk(res[21] == 0, "全程没有所有权违规（PERR=0）", "PERR=0x%x" % res[21])

        print("\n      已跑拍数 = %d（%d 字搬运的主循环，27MHz 下约 %.1f ms）"
              % (res[22], 1000, res[22] / 27000.0))
        print("      结束时 STAT=0x%02x（busy=%d done=%d err=%d）"
              % (res[23], res[23] & 1, (res[23] >> 1) & 1, (res[23] >> 2) & 1))
    finally:
        try:
            d.halt()
        except Exception:
            pass
        try:
            d.ser.close()
        except Exception:
            pass

    print("\nCPU 现在停着，0x0 里是刚下载的探针程序。"
          "要回到 bootloader：重新上电 / 重下比特流。")
    return finish()


def finish():
    print("\n==== %d PASS / %d FAIL ====" % (n_ok, n_bad))
    return 1 if n_bad else 0


if __name__ == "__main__":
    sys.exit(main())
