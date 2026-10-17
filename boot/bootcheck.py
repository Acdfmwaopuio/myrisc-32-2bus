#!/usr/bin/env python3
"""bootcheck.py -- 上板验证 bootloader：卡上的 MAIN.EXE 真的被搬进了 0x4000

和 smoke_check.py 的区别
------------------------
  smoke_check.py   验**载荷**（用 0x0 跳板，绕开 bootloader）
  bootcheck.py     验**bootloader**（整条真实链路：卡 -> 卡文件系统 -> 搬运 -> 跳）

凭什么说"是它搬的"
------------------
  光看 0x4000 里有正确字节是不够的：上一次跑留下的也在那儿。所以这个脚本
  先**把 0x4000 那段擦成 0**，再放开 CPU 让 bootloader 跑一遍，然后才读回来
  比对。擦过之后还能变回来，就只可能是这次从卡上搬过来的。

判据（三条全过才 PASS）
-----------------------
  1. 0x4000 处 156 字节 == 本地 boot/build/main.exe（逐字节 + sha256）
  2. 停机时 PC 落在载荷段 0x4000-0xBFFF 内（说明真的跳过去执行了）
  3. 0x3FF8/0x3FFC 有载荷 crt0 写的栈帧（s0=0x4000, ra=main 的地址）

用法：
    bash boot/mkexe.sh && bash boot/mkboot.sh     # 先备好两份产物
    python3 boot/bootcheck.py                     # 默认 /dev/ttyUSB2
    python3 boot/bootcheck.py --port /dev/ttyUSB2 --wait 3
"""
import argparse
import hashlib
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "tops", "dbg"))
import dbg_host as D  # noqa: E402

PAYLOAD_LO, PAYLOAD_HI = 0x4000, 0xC000


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", default="/dev/ttyUSB2")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--hex", default=os.path.join(HERE, "build", "bootloader.hex"),
                    help="bootloader 镜像（$readmemh hex）")
    ap.add_argument("--exe", default=os.path.join(HERE, "build", "main.exe"),
                    help="卡上那份 MAIN.EXE 的本地副本，用来逐字节比对")
    ap.add_argument("--wait", type=float, default=3.0,
                    help="放开 CPU 后等多久（SD 初始化 + 读文件 + 搬运）")
    a = ap.parse_args()

    want = open(a.exe, "rb").read()
    mem = D.load_hex(a.hex)
    base, img = D.image_bytes(mem)
    print("bootloader %s：%d 字节  载荷窗口 0x%04X" % (a.hex, len(img), PAYLOAD_LO))
    print("本地载荷   %s：%d 字节  sha256=%s"
          % (a.exe, len(want), hashlib.sha256(want).hexdigest()[:16]))

    d = D.Dbg(a.port, a.baud, 10, False)
    if not d.ping():
        sys.exit("!! PING 失败：检查端口（调试口，SIPEED if01）")

    # 下载期间让 CPU 停在 PC=0
    d.reset(stay_halted=True)
    d.halt(sync=True)

    cnt, bsum, n, st = d.burst_w(base, img)
    if st != D.ST_OK or cnt != len(img):
        sys.exit("!! 下载 bootloader 失败：status=%s count=%s" % (D.st_name(st), cnt))
    print("下载 bootloader OK（%d 字节，重传 %d 次）" % (cnt, n - 1))

    # ★ 关键的对照组：把载荷窗口先擦成 0
    zeros = b"\x00" * 256
    d.burst_w(PAYLOAD_LO, zeros)
    st, before = d.burst_r(PAYLOAD_LO, 16)
    if any(before):
        sys.exit("!! 擦不干净，0x4000 前 16 字节还是 %s" % before.hex())
    print("已把 0x%04X 起 256 字节擦成 0（对照组）" % PAYLOAD_LO)

    # 放开 CPU：bootloader 读卡 -> 搬 -> 跳
    d.reset()
    time.sleep(a.wait)
    d.halt(sync=True)

    st, regs = d.read_all_regs()
    if st is None or len(regs) < 18:
        sys.exit("!! 读寄存器失败")
    pc = regs[16]

    st, got = d.burst_r(PAYLOAD_LO, len(want))
    st2, frame = d.burst_r(0x3FF0, 16)
    d.reset()                     # 放开 CPU，让载荷接着跑（LED 流水）
    d.ser.close()

    w = [int.from_bytes(frame[i:i + 4], "little") for i in range(0, 16, 4)]
    s0, ra = w[2], w[3]
    print()
    print("停机后 PC = 0x%08X" % pc)
    print("0x4000 前 16 字节: " + " ".join("%02X" % b for b in got[:16]))
    print("本地 main.exe 前 16: " + " ".join("%02X" % b for b in want[:16]))
    print("sha256 卡上/本地: %s / %s"
          % (hashlib.sha256(got).hexdigest()[:16], hashlib.sha256(want).hexdigest()[:16]))
    print("载荷栈帧 0x3FF8(s0)=0x%08X  0x3FFC(ra)=0x%08X" % (s0, ra))

    ok = True
    if got == want:
        print("ok   搬过来的字节和本地 main.exe 逐字节一致")
    else:
        print("FAIL 字节不一致（首个差异见下）")
        for i, (x, y) in enumerate(zip(got, want)):
            if x != y:
                print("     @ +%d 卡上 %02X 本地 %02X" % (i, x, y))
                break
        ok = False

    if PAYLOAD_LO <= pc < PAYLOAD_HI:
        print("ok   PC=0x%08X 落在载荷段，说明跳过去执行了" % pc)
    else:
        print("FAIL PC=0x%08X 不在 0x%04X-0x%04X 内" % (pc, PAYLOAD_LO, PAYLOAD_HI - 1))
        ok = False

    if s0 == PAYLOAD_LO and PAYLOAD_LO <= ra < PAYLOAD_HI:
        print("ok   载荷 crt0 的栈帧在（s0=0x4000, ra=0x%08X）" % ra)
    else:
        print("FAIL 载荷栈帧不对：s0=0x%08X ra=0x%08X" % (s0, ra))
        ok = False

    print()
    print("RESULT: " + ("PASS —— bootloader 完整链路通了；现在盯 LED 的流水"
                        if ok else "FAIL"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
