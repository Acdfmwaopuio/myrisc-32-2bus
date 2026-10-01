#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""板上自检：8 位准双向 GPIO（ODR / IDR + 弱上拉）

    python3 tops/dbg/gpio_check.py            # 默认 /dev/ttyUSB1
    python3 tops/dbg/gpio_check.py --no-resume # 跑完停在 HALT，不继续游走

它做三件事：
    1. 把 tops/dbg/prog/gpio_check.s 下载进 RAM，RESET 让它跑；
    2. 程序把 GPIO 折腾一遍（每次读回的 IDR 都写进 0x0F00 的结果块），
       主机 HALT 之后把结果块读回来**逐项判定**；
    3. 判完再 RESUME，程序进入"逐位游走"，方便拿 LED/万用表按引脚顺序确认。

为什么写成"程序 + 结果块"
-------------------------
    ⚠ 这条**已经不是能力限制**了：DM 现在内存和 MMIO 平等，主机对 0xFFFF_F800
      发 LB/SB 是可以的（见 tops/dbg/dbg.v 文件头）。本脚本保留"程序自己读、
      结果写 RAM、主机读 RAM"这条路，是因为它顺带把**另一件事**也验了：
      "CPU 用 lw/sw 访问 GPIO 寄存器"这条路径本身对不对。
      而且它一次能把 12 个判据一起带回去（主机逐字节读要 1.4ms/字节），
      比主机一条条 LB 高效得多。

    （历史：早先 DM 有个 RAM_LIMIT = 0x8000 的地址上界，够不到 MMIO，才只能
      绕道程序。那个上界已经废除。）

板上跑之前先烧新比特流（gpio_reg 已经改成 8 位、引脚也换了，必须重新综合）：
    cd tops/dbg && make just_run

判据里最要紧的一条
------------------
    `ODR=0xFF 之后 IDR 期望 0xFF` —— 8 位全是"输出级释放"，高电平**只能**来自
    引脚约束里的 PULL_MODE=UP。它读到 0xFF 就说明弱上拉真的在起作用；
    读到 0x00 就说明 .cst 里的 PULL_MODE 没生效（或者被写成了 NONE）。
    哪一位是 0，脚本会把对应的物理引脚号打出来。
"""

import argparse
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from dbg_host import (Dbg, T, ST_OK, PING_MAGIC,            # noqa: E402
                      load_hex, image_bytes, assemble, st_name)

RES_BASE = 0x0F00

# 引脚映射：必须与 tops/dbg/dbg.cst 一致（gpio[0] 是 LSB）
PINS = [79, 86, 49, 55, 48, 51, 54, 56]
PNAME = ["WS2812 DIN", "排针", "排针", "MAX98357A I2S_WS",
         "LCD_DEN", "排针", "MAX98357A I2S_DIN", "MAX98357A I2S_BCLK"]

# 结果字下标（与 tops/dbg/prog/gpio_check.s 头部的表一一对应）
R_ODR0      = 0     # ODR 复位值                 期望 0x00
R_IDR_FF    = 1     # ODR=0xFF 后的 IDR          期望 0xFF  ← 弱上拉
R_IDR_00    = 2     # ODR=0x00 后的 IDR          期望 0x00
R_IDR_A5    = 3     # ODR=0xA5 后的 IDR          期望 0xA5
R_ODR_A5    = 4     # ODR 回读                   期望 0xA5
R_IDR_55    = 5     # ODR=0x55 后的 IDR          期望 0x55
R_IDR_AA    = 6     # ODR=0xAA 后的 IDR          期望 0xAA
R_UNIMPL_RD = 7     # 读未实现偏移 +0x08         期望 0x00
R_ODR_AFT   = 8     # 写未实现偏移后的 ODR 回读   期望 0x55
R_ODR_IDEM  = 9     # 连写 3 次 0x33 后的 ODR     期望 0x33
R_IDR_IDEM  = 10    # 连写 3 次 0x33 后的 IDR     期望 0x33
R_IDR_FF2   = 11    # 收尾 ODR=0xFF 后的 IDR      期望 0xFF
R_DONE      = 15    # 完成标志                    期望 1


def bitlist(v, n=8):
    """把 8 位值展开成 'k:引脚号' 的列表，用于指出是**哪几位**不对"""
    return " ".join("gpio[%d]=pin%d(%s)" % (k, PINS[k], PNAME[k])
                    for k in range(n) if (v >> k) & 1)


def diffbits(got, exp, n=8):
    bad = []
    for k in range(n):
        g = (got >> k) & 1
        e = (exp >> k) & 1
        if g != e:
            bad.append("gpio[%d]=pin %d(%s): 读到 %d 期望 %d"
                       % (k, PINS[k], PNAME[k], g, e))
    return bad


def main():
    ap = argparse.ArgumentParser(
        description="8 位准双向 GPIO 的板上自检（ODR/IDR + 弱上拉）",
        formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", default="/dev/ttyUSB1")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--secs", type=float, default=0.5,
                    help="RESET 之后等多久再 HALT 读数（自检本身只要几十微秒）")
    ap.add_argument("--no-resume", action="store_true",
                    help="读完之后不放回 CPU（默认放回去，让它继续逐位游走）")
    ap.add_argument("--tries", type=int, default=10)
    ap.add_argument("-v", "--verbose", action="store_true")
    args = ap.parse_args()

    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    asm_src = os.path.join(root, "tops/dbg/prog/gpio_check.s")
    if not os.path.exists(asm_src):
        sys.exit("找不到 %s" % asm_src)

    t = T()
    print("端口 %s @ %d baud" % (args.port, args.baud))
    d = Dbg(args.port, args.baud, args.tries, args.verbose)
    d.drain(0.3)

    # ---- [1] 链路 ----
    st, dat, _ = d.ping()
    if not t.chk(st == ST_OK and dat == PING_MAGIC,
                 "PING -> data=%08x" % (dat or 0),
                 "PING 失败（status=%s data=%s）—— 先确认板子跑的是新比特流"
                 "（gpio_reg 改过，必须重新综合 + make just_run）"
                 % (st_name(st), dat)):
        print("\n=== FAIL：链路不通，后面的不用测了 ===")
        return 1

    # ---- [2] HALT（DM 只能在 CPU 停住时碰总线）----
    st, _, _ = d.halt()
    if not t.chk(st == ST_OK, "HALT -> OK", "HALT 回了 %s" % st_name(st)):
        return 1

    # ---- [3] 下载并逐字节回读校验 ----
    hex_path = assemble(asm_src, "/tmp/gpio_check.hex")
    mem = load_hex(hex_path)
    base, img = image_bytes(mem)
    print("    镜像 %d 字节，地址 0x%08x..0x%08x" % (len(img), base, base + len(img) - 1))

    cnt, bsum, n, st = d.burst_w(base, img)
    if not t.chk(st == ST_OK and cnt == len(img) and bsum == (sum(img) & 0xFFFF),
                 "BURST_W 下载 %d 字节（重传 %d 次）" % (len(img), n - 1),
                 "BURST_W 失败：status=%s count=%s" % (st_name(st), cnt)):
        return 1

    diff = []
    for k, v in enumerate(img):
        st, dat, _ = d.lb(base + k)
        if st != ST_OK or (dat & 0xFF) != v:
            diff.append("0x%04x: 写 %02x 读 %s" % (base + k, v, dat))
            if len(diff) >= 4:
                break
    if not t.chk(not diff, "逐字节回读：%d 字节全等" % len(img),
                 "回读不一致：\n        " + "\n        ".join(diff)):
        return 1

    # ---- [4] RESET 让程序跑自检 ----
    st, _, _ = d.reset()
    if not t.chk(st == ST_OK, "RESET -> OK（程序开始跑 GPIO 自检）",
                 "RESET 回了 %s" % st_name(st)):
        return 1
    time.sleep(args.secs)

    st, _, _ = d.halt()
    if not t.chk(st == ST_OK, "自检跑完，HALT -> OK", "HALT 回了 %s" % st_name(st)):
        return 1

    # ---- [5] 读回结果块 ----
    res = []
    for k in range(16):
        st, dat, _ = d.lb(RES_BASE + k * 4)
        if st != ST_OK:
            t.fail("读结果字 0x%04x 失败：%s" % (RES_BASE + k * 4, st_name(st)))
            return 1
        res.append(dat & 0xFF)
    print("    结果块 0x%04x：%s" % (RES_BASE, " ".join("%02x" % v for v in res)))

    if not t.chk(res[R_DONE] == 1,
                 "自检跑完（完成标志 = 1）",
                 "完成标志 = %02x —— 程序没跑到最后（卡住了？）" % res[R_DONE]):
        return 1

    # ---- [6] 逐项判定 ----
    print("-- A. 基本读写 --")
    t.chk(res[R_ODR0] == 0x00, "ODR 复位值 = 0x00",
          "ODR 复位值是 %02x，期望 0x00" % res[R_ODR0])
    t.chk(res[R_ODR_A5] == 0xA5, "ODR 回读 = 0xA5（读的是'我写的'）",
          "ODR 回读 %02x，期望 0xA5" % res[R_ODR_A5])

    print("-- B. 准双向：写 0 强拉低 --")
    t.chk(res[R_IDR_00] == 0x00, "ODR=0x00 -> IDR=0x00（8 位都强驱动低）",
          "ODR=0x00 之后 IDR=%02x，期望 0x00：%s"
          % (res[R_IDR_00], bitlist(res[R_IDR_00])))

    print("-- C. 准双向：写 1 释放 + 弱上拉（本自检的核心）--")
    if res[R_IDR_FF] == 0xFF:
        t.ok("ODR=0xFF -> IDR=0xFF（8 位都靠弱上拉拉到高）")
    else:
        t.fail("ODR=0xFF 之后 IDR=%02x，期望 0xFF —— 写 1 的位应该是"
               "「输出级释放 + 外部弱上拉」；读到 0 说明这一位的上拉没生效"
               "（.cst 的 PULL_MODE=UP 漏了/写成了 NONE），或者这个脚被外部拉住了："
               "\n        %s" % (res[R_IDR_FF], "；".join(
                   diffbits(res[R_IDR_FF], 0xFF))))

    t.chk(res[R_IDR_FF2] == 0xFF, "收尾再验一次上拉：IDR=0xFF",
          "收尾 IDR=%02x，期望 0xFF：%s"
          % (res[R_IDR_FF2], "；".join(diffbits(res[R_IDR_FF2], 0xFF))))

    print("-- D. 逐位独立 --")
    for idx, want, nm in ((R_IDR_A5, 0xA5, "0xA5"), (R_IDR_55, 0x55, "0x55"),
                          (R_IDR_AA, 0xAA, "0xAA")):
        t.chk(res[idx] == want,
              "ODR=%s -> IDR=%s（写 1 的位靠上拉、写 0 的位强低）" % (nm, nm),
              "ODR=%s 之后 IDR=%02x：%s"
              % (nm, res[idx], "；".join(diffbits(res[idx], want))))

    print("-- E. 地址译码（不许松译码/别名）--")
    t.chk(res[R_UNIMPL_RD] == 0x00, "读未实现偏移 +0x08 -> 0",
          "读 +0x08 读到 %02x，期望 0（别把别的寄存器别名过来了）" % res[R_UNIMPL_RD])
    t.chk(res[R_ODR_AFT] == 0x55, "写未实现偏移不影响 ODR",
          "写 +0x08 之后 ODR 变成 %02x，期望 0x55" % res[R_ODR_AFT])

    print("-- F. 幂等（同一个值连写 3 次）--")
    t.chk(res[R_ODR_IDEM] == 0x33, "连写 3 次 0x33 -> ODR=0x33",
          "ODR=%02x，期望 0x33" % res[R_ODR_IDEM])
    t.chk(res[R_IDR_IDEM] == 0x33, "连写 3 次 0x33 -> IDR=0x33",
          "IDR=%02x，期望 0x33：%s"
          % (res[R_IDR_IDEM], "；".join(diffbits(res[R_IDR_IDEM], 0x33))))

    # ---- [7] 引脚表：给人工确认引出顺序用 ----
    print()
    print("    引脚映射（gpio[0] 是 LSB，与 tops/dbg/dbg.cst 一致）：")
    for k in range(8):
        print("      gpio[%d] -> pin %-3d  %s" % (k, PINS[k], PNAME[k]))
    print("    程序现在在**逐位游走**：ODR = 0x01,0x02,...,0x80 每档约 0.4 秒，")
    print("    也就是每一瞬间只有一位是弱高（其余强低）。拿 LED/万用表量哪个脚")
    print("    是高，就知道它对应 gpio 的第几位 —— 这是唯一能确认**物理引出顺序**")
    print("    的办法，软件自己看不到。")

    if not args.no_resume:
        st, _, _ = d.resume()
        t.chk(st == ST_OK, "RESUME -> OK（继续逐位游走，可以开始量了）",
              "RESUME 回了 %s" % st_name(st))

    print()
    if t.bad == 0:
        print("=== PASS：%d 项全过（含重传 %d 次）===" % (t.n, d.n_retry))
    else:
        print("=== FAIL：%d/%d 项没过（含重传 %d 次）===" % (t.bad, t.n, d.n_retry))
    return 1 if t.bad else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("\n中断。板子可能停在 HALT，重新跑一次脚本或按按键复位即可。")
        sys.exit(130)
