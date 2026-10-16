#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""devices/sdram/board_dm_test.py —— 用调试模块（DM）直接测片上 SDRAM【设备级】

    python3 devices/sdram/board_dm_test.py [串口]

不下载任何程序、不重新综合：DM 的总线口就是主机口 0（CPU 那个口），所以它走的
正是 CPU 走的那条路 —— 北桥译码 -> 设备 11（数据窗口）/ 设备 12（配置口）。

它证明的是**设备与桥**；CPU 的 LOAD/STORE 微码由 board_cpu_test.py（下载 C 程序）管。
两支都跑过才算把"CPU 能读写 SDRAM"这条链走完。

测什么
------
  [1] 链路 + HALT
  [2] 配置口 STATUS：init_done 必须为 1（200us 上电序列在硅上跑完）
  [3] REF_DONE 在动（自动刷新机在跑）
  [4] 数据窗口字节读写：跨 8MB 的地址、同字四道 byte-lane 隔离、不别名
  [5] 512 字节流式往返（逐字节比对），低端 + 顶端附近各一遍
  [6] 8MB 边界：窗口外必须报 BAD_ADDR（不是静默成功）
  [7] 保持性：写一页 -> 等 5 秒 -> 读回原样（"刷新真的在工作"的功能证据）
  [8] 所有权：own[11]=1 后 DM 访问窗口必须回 OWN + PERR，随后恢复

实测（2026-10-17，Tang Nano 20K，带 SDRAM 的 dbg 比特流）：23 PASS / 0 FAIL。
"""
import sys
import time

import board_dbg as B
import dbg_host as H

WIN = 0x00800000              # SDRAM 数据窗口（8MB）
CFG = 0xFFFFE800              # SDRAM 配置口（设备 12，槽 26）
OWN = 0xFFFFFC20              # bus_ctrl：+0x00 OWN / +0x04 PERR
PERR = 0xFFFFFC24

STATE_NAME = {0: "INIT", 1: "CONFIG", 2: "IDLE", 3: "READ", 4: "WRITE", 5: "REFRESH"}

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


def status(d):
    st, v = B.lb(d, CFG + 0x08)
    if v is None:
        return None
    return {"raw": v, "busy": v & 1, "init_done": (v >> 1) & 1,
            "refresh_pending": (v >> 2) & 1, "force_refresh": (v >> 3) & 1,
            "refresh_active": (v >> 4) & 1, "state": (v >> 5) & 7}


def main():
    d = B.open_dbg(sys.argv[1] if len(sys.argv) > 1 else None)
    try:
        # ---- [1] HALT -------------------------------------------------------
        print("\n[1] 停机")
        st, _, _ = d.halt()
        chk(st == H.ST_OK, "HALT -> %s" % H.st_name(st))
        st, _ = B.lb(d, 0x0000)
        chk(st == H.ST_OK, "停机后 LB(0x0000) 可用（总线互斥已放开）", H.st_name(st))

        # ---- [2] STATUS -----------------------------------------------------
        print("\n[2] 配置口 STATUS @ %08x" % (CFG + 8))
        states = {}
        init_all = True
        for _ in range(20):
            s = status(d)
            if s is None:
                chk(False, "STATUS 读不到")
                break
            states[s["state"]] = states.get(s["state"], 0) + 1
            if not s["init_done"]:
                init_all = False
            time.sleep(0.005)
        else:
            print("      20 次采样 state 直方图：%s"
                  % ", ".join("%s:%d" % (STATE_NAME.get(k, k), v) for k, v in sorted(states.items())))
            chk(init_all, "init_done 一直为 1（200us 上电序列跑完）")
            chk(set(states) <= {2, 5}, "state 只出现 IDLE/REFRESH（CPU 停着，没有业务流量）",
                "出现了 %s" % sorted(states))

        # ---- [3] REF_DONE 在动 ----------------------------------------------
        print("\n[3] REF_DONE @ %08x（累计自动刷新次数；LB 只能读低 8 位）" % (CFG + 0x0C))
        st, v0 = B.lb(d, CFG + 0x0C)
        time.sleep(1.0)
        st, v1 = B.lb(d, CFG + 0x0C)
        print("      低字节 %s -> %s（间隔 1 秒）"
              % ("?" if v0 is None else "0x%02x" % v0, "?" if v1 is None else "0x%02x" % v1))
        chk(v0 is not None and v1 is not None and v0 != v1,
            "REF_DONE 在动（自动刷新机在硅上跑）", "读回 %s/%s" % (v0, v1))

        # ---- [4] 地址铺开 + 道隔离 -------------------------------------------
        print("\n[4] 数据窗口字节读写（跨 8MB）")
        addrs = [WIN + 0x0, WIN + 0x4, WIN + 0x100, WIN + 0x1000,
                 WIN + 0x0001_0000, WIN + 0x0010_0000, WIN + 0x0020_0000,
                 WIN + 0x0040_0000, WIN + 0x007F_FFFC, WIN + 0x007F_FFFF]
        bad = []
        for i, a in enumerate(addrs):
            val = (0x5A + i * 7) & 0xFF
            st = B.sb(d, a, val)
            st2, got = B.lb(d, a)
            if st != H.ST_OK or st2 != H.ST_OK or got != val:
                bad.append("%08x: 写 %s 读 %s/%s" % (a, H.st_name(st), H.st_name(st2),
                                                     "?" if got is None else "0x%02x" % got))
        chk(not bad, "%d 个地址写什么读什么" % len(addrs), "; ".join(bad))

        lv = [0x11, 0x22, 0x33, 0x44]
        for k in range(4):
            B.sb(d, WIN + 0x40 + k, lv[k])
        got = [B.lb(d, WIN + 0x40 + k)[1] for k in range(4)]
        chk(got == lv, "同字四道隔离：写 %s 读 %s"
            % (["0x%02x" % v for v in lv], ["?" if g is None else "0x%02x" % g for g in got]))

        alias = [WIN + 0x0010_0000, WIN + 0x0020_0000, WIN + 0x0040_0000]
        for i, a in enumerate(alias):
            B.sb(d, a, 0xA0 + i)
        got = [B.lb(d, a)[1] for a in alias]
        chk(got == [0xA0, 0xA1, 0xA2], "A20/A21/A22 不别名：读回 %s"
            % ["?" if g is None else "0x%02x" % g for g in got])

        # ---- [5] 流式往返 ----------------------------------------------------
        print("\n[5] 512 字节流式往返（走 DM 的 BURST_W/BURST_R；速度受串口限制，"
              "这条测的是完整性）")
        for base, tag in ((WIN + 0x2000, "低端"), (WIN + 0x007F_0000, "顶端附近")):
            pat = bytes(((i * 37 + 11) & 0xFF) for i in range(512))
            t0 = time.time()
            cnt, sum16, tries, st = d.burst_w(base, pat)
            dt = time.time() - t0
            chk(st == H.ST_OK and cnt == 512 and sum16 == (sum(pat) & 0xFFFF),
                "burst_w %s @%08x：count=%s sum16=%s status=%s"
                % (tag, base, cnt, sum16, H.st_name(st)))
            st2, back = d.burst_r(base, 512)
            if st2 == H.ST_OK and back == pat:
                chk(True, "512 字节逐字节一致（%s，写用 %.2f s）" % (tag, dt))
            else:
                diff = [i for i in range(min(len(back or b""), 512)) if back[i] != pat[i]]
                chk(False, "512 字节逐字节一致（%s）" % tag,
                    "首个不一致 @+%d" % diff[0] if diff else "status=%s" % H.st_name(st2))

        # ---- [6] 8MB 边界 ---------------------------------------------------
        print("\n[6] 窗口边界")
        st, _ = B.lb(d, WIN + 0x7F_FFFF)
        chk(st == H.ST_OK, "窗口内最后一个字节 %08x -> OK" % (WIN + 0x7F_FFFF), H.st_name(st))
        st, _ = B.lb(d, WIN + 0x80_0000)
        chk(st == H.ST_BAD_ADDR, "窗口外 %08x -> BAD_ADDR" % (WIN + 0x80_0000), H.st_name(st))
        st, _ = B.lb(d, WIN - 1)
        chk(st == H.ST_BAD_ADDR, "窗口前一个字节 %08x -> BAD_ADDR" % (WIN - 1), H.st_name(st))
        st = B.sb(d, WIN + 0x80_0000, 0x5A)
        chk(st == H.ST_BAD_ADDR, "窗口外写也 -> BAD_ADDR（不是静默丢）", H.st_name(st))

        # ---- [7] 保持性（刷新真的在工作）-------------------------------------
        print("\n[7] 保持性：写一页 -> 等 5 秒 -> 读回")
        base = WIN + 0x0001_0000
        pat = bytes(((i * 91 + 7) & 0xFF) for i in range(64))
        cnt, sum16, tries, st = d.burst_w(base, pat)
        print("      已写入 64 字节 @%08x（count=%s），等 5 秒…（这 5 秒里没有总线流量，"
              "只有自动刷新）" % (base, cnt))
        time.sleep(5.0)
        st2, back = d.burst_r(base, 64)
        s = status(d)
        chk(st2 == H.ST_OK and back == pat, "5 秒后 64 字节原样（刷新没饿死）",
            "status=%s 读回=%s" % (H.st_name(st2), "?" if back is None else back[:8].hex()))
        print("      此刻 STATUS：state=%s busy=%d refresh_active=%d"
              % (STATE_NAME.get(s["state"], s["state"]), s["busy"], s["refresh_active"]))

        # ---- [8] 所有权：own[11] 与 PERR -------------------------------------
        print("\n[8] 所有权（own[11] = SDRAM 数据窗口归 DMA）")
        print("      ⚠ DM 的 SB 把字节复制到 4 条道、而 bus_ctrl 只看 wdata[15:0]，")
        print("        所以 SB(%08x, 0x08) 实际置起的是 bit3+bit11（见 board_dbg.py）" % (OWN + 1))
        B.sb(d, OWN + 1, 0x08)
        st, own_low = B.lb(d, OWN)
        chk(st == H.ST_OK and own_low == 0x08, "OWN 低字节 = 0x%02x（bit3+bit11）"
            % (0x08 if own_low is None else own_low))
        st, _ = B.lb(d, WIN)
        chk(st == H.ST_OWN, "归 DMA 后 DM(=CPU 口) 访问窗口 -> OWN", H.st_name(st))
        st, perr = B.lb(d, PERR)
        print("      PERR 低字节 = %s（[6]p_mem [5]p_cpu [4]p_dma [3:0]p_dev）"
              % ("?" if perr is None else "0x%02x" % perr))
        chk(perr not in (None, 0), "违规被记进 PERR（粘滞）", "读到 %s" % perr)
        if perr is not None:
            chk((perr >> 5) & 1 == 1 and (perr & 0xF) == 11,
                "违规方 = CPU、设备号 = 11（SDRAM 数据窗口）",
                "p_cpu=%d p_dev=%d" % ((perr >> 5) & 1, perr & 0xF))

        B.sb(d, PERR + 1, 0x80)        # W1C：写 bit15 清记录
        B.sb(d, OWN, 0x00)             # 恢复：全归 CPU
        st, own_low = B.lb(d, OWN)
        chk(own_low == 0, "OWN 已恢复为 0（全 CPU）", "读到 %s" % own_low)
        st, _ = B.lb(d, WIN)
        chk(st == H.ST_OK, "恢复后窗口又能访问 -> OK", H.st_name(st))
        st, perr = B.lb(d, PERR)
        chk(perr == 0, "PERR 已清零", "读到 %s" % perr)

        # ---- [9] 收尾 -------------------------------------------------------
        print("\n[9] 收尾：RESUME（让 CPU 回到它原来的程序）")
        d.resume()

    finally:
        try:
            d.ser.close()
        except Exception:
            pass

    print("\n==== %d PASS / %d FAIL ====" % (n_ok, n_bad))
    return 1 if n_bad else 0


if __name__ == "__main__":
    sys.exit(main())
