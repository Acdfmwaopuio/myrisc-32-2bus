#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""devices/sdram/board_cpu_test.py —— 下载 C 程序、跑、读回结果块判定【CPU 路径】

    python3 devices/sdram/board_cpu_test.py                 # 默认
    python3 devices/sdram/board_cpu_test.py --port /dev/ttyUSB1
    python3 devices/sdram/board_cpu_test.py --no-uart       # 不读用户串口

和 board_dm_test.py 的分工
--------------------------
  * board_dm_test.py —— DM 的 LB/SB **直接往总线注事务**，证明"设备 + 北桥"好；
  * 这一支 —— 下载 board_cpu_test.c 到 0x0 跑，走的是 **CPU 的 LOAD/STORE 微码**
    （req_byte_en 怎么产生、读回数据怎么掩码、非对齐地址怎么进窗口层）。
  两支都绿才算"CPU 能读写 SDRAM"这条链完整。

程序把每次检查的结果和自己量的拍数写进 RAM 结果块（0x7F00 起，契约见
board_cpu_test.c 文件头），主机 HALT 之后用 LB 读回来判定；同时把程序打在
**用户串口**（UART1，pin 73/74）上的字符串显示出来 —— 串口只是给人看的，
判定只认结果块。

⚠ 下载会在 0x0 覆盖比特流里的上电程序（bootloader）。要回去：重新上电 / 重下比特流。
"""
import argparse
import os
import sys
import time

import board_dbg as B
import dbg_host as H

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "board_cpu_test.c")
WORK = "/tmp/sdram_cpu_test"
RES_ADDR = 0x7F00

MARK_START = 0x5A5A0001
MARK_DONE = 0xA5A50000
MARK_SENTINEL = 0xDEADDEAD

STATE_NAME = {0: "INIT", 1: "CONFIG", 2: "IDLE", 3: "READ", 4: "WRITE", 5: "REFRESH"}
NAMES = ["标记", "失败条数", "首错编号", "首错读回", "首错期望",
         "刷新次数", "期间拍数", "1KB写拍数", "1KB读拍数", "STATUS"]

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
    ap = argparse.ArgumentParser(description="SDRAM 板上自检（CPU 路径 / C 程序）")
    ap.add_argument("--port", default=None, help="DM 串口（默认自动找 by-id）")
    ap.add_argument("--uart", default=None,
                    help="用户串口（默认自动找 CH340/by-id）；程序会往它打字符串")
    ap.add_argument("--no-uart", action="store_true", help="不读用户串口")
    args = ap.parse_args()

    d = B.open_dbg(args.port)
    uart = None if args.no_uart else B.open_user_uart(args.uart)
    if uart is not None:
        print("用户串口：%s" % uart.port)

    try:
        # ---- 编译（cproc -> qbe -> 汇编器）并确认没有乘除法 ----------------
        print("\n[1] 编译")
        hexp = H.build_program(SRC, WORK + ".hex")
        asm = hexp + ".asm"
        if os.path.exists(asm):
            import re
            hits = sorted(set(re.findall(r"^\s*(mul\w*|div\w*|rem\w*)\s",
                                         open(asm).read(), re.M)))
            chk(not hits, "生成的汇编里没有 mul/div/rem（不依赖比特流里的乘除单元）",
                "出现 %s" % hits)
        mem = H.load_hex(hexp)
        lo, img = H.image_bytes(mem)
        print("      镜像 %d 字节 @%08x" % (len(img), lo))

        # ---- 哨兵 + 下载 ---------------------------------------------------
        print("\n[2] 下载")
        st, _, _ = d.halt()
        chk(st == H.ST_OK, "HALT -> %s" % H.st_name(st))
        for k in range(4):
            B.sb(d, RES_ADDR + k, 0xDE)          # 哨兵 0xDEADDEAD
        cnt, sum16, tries, st = d.burst_w(lo, img)
        chk(st == H.ST_OK and cnt == len(img),
            "BURST_W 下载 count=%s sum16=%s status=%s 重传=%d"
            % (cnt, sum16, H.st_name(st), tries - 1))

        # ---- 跑，同时收用户串口的字符串 ------------------------------------
        print("\n[3] 跑 + 收用户串口")
        d.reset()
        text = b""
        t0 = time.time()
        while time.time() - t0 < 1.2:
            if uart is not None and uart.in_waiting:
                text += uart.read(uart.in_waiting)
            else:
                time.sleep(0.02)
        d.halt()
        if text:
            for line in text.decode("ascii", "replace").replace("\r\n", "\n").split("\n"):
                if line.strip():
                    print("      串口 | %s" % line.rstrip())
        elif uart is not None:
            print("      串口 | （没收到东西 —— 波特率/接线？判定仍看结果块）")

        # ---- 读回结果块判定 -------------------------------------------------
        print("\n[4] 结果块 @%08x" % RES_ADDR)
        res = [B.rd32(d, RES_ADDR + 4 * k) for k in range(10)]
        for k, nm in enumerate(NAMES):
            print("      RES[%d] %-10s = 0x%08x  %d" % (k, nm, res[k], res[k]))

        print("\n[5] 判定")
        if res[0] == MARK_SENTINEL:
            chk(False, "程序跑起来了", "还是哨兵 0xDEADDEAD —— 0x0 不是它，或 RESET 没生效")
        elif res[0] == MARK_START:
            chk(False, "程序跑到结束", "0x5A5A0001 = 已开始未结束，多半卡在某个 SDRAM 访问上")
        else:
            chk(res[0] == MARK_DONE, "程序跑完（标记 0x%08x）" % res[0])
            chk(res[1] == 0, "所有检查都对（对齐/非对齐/跨字/逐字节/1KB 块）",
                "%d 条失败，第一条 #%d：读 0x%08x 期望 0x%08x"
                % (res[1], res[2], res[3], res[4]))
            if res[5] and res[6]:
                per = res[6] / res[5]
                chk(330 <= per <= 440,
                    "自动刷新 %d 次 / %d 拍 = 每 %.1f 拍一次（REF_PERIOD 默认 384，"
                    "偏差 %.1f%%）" % (res[5], res[6], per, abs(per - 384) * 100 / 384))
            else:
                chk(False, "刷新计数/拍数非 0", "res[5]=%d res[6]=%d" % (res[5], res[6]))
            if res[7] and res[8]:
                print("      CPU 侧吞吐：写 %d 拍/字、读 %d 拍/字"
                      % (res[7] // 256, res[8] // 256))
            print("      跑完时 STATUS = 0x%02x（state=%s busy=%d refresh_active=%d）"
                  % (res[9] & 0xFF, STATE_NAME.get((res[9] >> 5) & 7, "?"),
                     res[9] & 1, (res[9] >> 4) & 1))
    finally:
        try:
            d.halt()
        except Exception:
            pass
        try:
            d.ser.close()
        except Exception:
            pass
        if uart is not None:
            try:
                uart.close()
            except Exception:
                pass

    print("\nCPU 现在停着，0x0 里是刚下载的自检程序。"
          "要回到 bootloader：重新上电 / 重下比特流。")
    print("==== %d PASS / %d FAIL ====" % (n_ok, n_bad))
    return 1 if n_bad else 0


if __name__ == "__main__":
    sys.exit(main())
