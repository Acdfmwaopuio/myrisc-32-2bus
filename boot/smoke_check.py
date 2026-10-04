#!/usr/bin/env python3
"""上板验证 boot/build/smoke.hex：跳板把 CPU 送到 0x4000，载荷真的跑起来了。

LED 是给眼睛看的；这个脚本要的是**数据**上的证据。

凭什么说载荷跑了
----------------
  载荷是 C 程序，qbe 插进来的 crt0 把 sp 设成 0x4000，main() 一进来就是
      addi sp, sp, -8 ; sw sp,s0,0 ; sw sp,ra,4
  也就是往 0x3FF8 / 0x3FFC 各写一个字。这两笔**只有 CPU 真的执行到 0x4000
  才会发生**：跳板镜像的空洞是填 0 下载的，所以那两个位置在跑之前是 0。

      s0/ra 有一个非 0          => 跳板 + 载荷这条链通了
      ra（0x3FFC）落在 0x4000 段内 => 再确认一次它真的是"从 main 调出去"的返回地址

用法：
    python3 boot/smoke_check.py                      # 默认 /dev/ttyUSB2
    python3 boot/smoke_check.py --port /dev/ttyUSB2 --hex boot/build/smoke.hex
"""
import argparse
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "tops", "dbg"))
import dbg_host as D  # noqa: E402

PAYLOAD_LO, PAYLOAD_HI = 0x4000, 0x8000


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", default="/dev/ttyUSB2")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--hex", default=os.path.join(HERE, "build", "smoke.hex"))
    ap.add_argument("--settle", type=float, default=1.5,
                    help="放开 CPU 后等多久再停机（够载荷跑完 main 的序言）")
    a = ap.parse_args()

    d = D.Dbg(a.port, a.baud, 10, False)
    if not d.ping():
        sys.exit("!! PING 失败：检查端口（应给调试口，SIPEED if01）")

    mem = D.load_hex(a.hex)
    base, img = D.image_bytes(mem)
    print("镜像 %s：0x%04X..0x%04X（%d 字节）" % (a.hex, base, base + len(img) - 1, len(img)))

    # 下载期间让 CPU 停在 PC=0（否则它会在半写状态下取指）
    d.reset(stay_halted=True)
    d.halt(sync=True)
    cnt, bsum, n, st = d.burst_w(base, img)
    if st != D.ST_OK or cnt != len(img) or bsum != (sum(img) & 0xFFFF):
        sys.exit("!! BURST_W 失败：status=%s count=%s sum16=%s（重传 %d 次）"
                 % (D.st_name(st), cnt, bsum, n - 1))
    print("下载 OK：%d 字节，sum16=0x%04X（重传 %d 次）" % (len(img), bsum, n - 1))

    # 放开跑，然后停机看它动过哪些内存
    d.reset()
    time.sleep(a.settle)
    d.halt(sync=True)

    st, regs = d.read_all_regs()
    if st is None or len(regs) < 18:
        sys.exit("!! 读寄存器失败")
    print("停机后 PC = 0x%08X  CUR_PC = 0x%08X" % (regs[16], regs[17]))

    st, b = d.burst_r(0x3FF0, 16)
    if st is None:
        sys.exit("!! 读 0x3FF0..0x3FFF 失败")
    w = [int.from_bytes(b[i:i + 4], "little") for i in range(0, 16, 4)]
    print("0x3FF0..0x3FFF = " + " ".join("%08X" % x for x in w))

    s0, ra = w[2], w[3]                      # 0x3FF8, 0x3FFC
    ok = True
    if s0 == 0 and ra == 0:
        print("!! 0x3FF8/0x3FFC 都还是 0 —— 载荷**没有**跑起来")
        print("   （跳板没跳过去 / 载荷被写坏 / 复位后没放开，都长这样）")
        ok = False
    else:
        if not (PAYLOAD_LO <= ra < PAYLOAD_HI):
            print("!! ra=0x%08X 不在载荷段 0x%04X-0x%04X 内，可疑"
                  % (ra, PAYLOAD_LO, PAYLOAD_HI))
            ok = False
        print("OK  0x3FF8(s0)=0x%08X  0x3FFC(ra)=0x%08X" % (s0, ra))

    d.reset()                                # 放开 CPU，让流水灯接着跑
    d.ser.close()
    print()
    print("RESULT: " + ("PASS —— 载荷已在 0x4000 上运行，现在盯 LED 的流水"
                        if ok else "FAIL"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
