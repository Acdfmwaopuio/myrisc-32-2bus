#!/usr/bin/env python3
"""devices/uart 上板测试 —— PC 侧校验（加强版）

配合 tops/uart-test/uart_test_top.v 使用。板上外壳的行为:

  1. 上电 / 按 KEY1 复位后, 发一行 "MyRISC-32 UART OK\\r\\n"
  2. 然后循环: 武装 RX -> 收一字节 -> 原样回显

所以本脚本测这些:

  0.  链路自检 + 往返延迟 —— 先确认链路活着, 顺便量出 USB latency timer 的影响
  A.  banner     —— 验 TX 通路 + 波特率
  A2. 复位回路   —— 静默 1 秒板子必须一声不吭 (反复复位才会反复发 banner)
  B.  对抗位图案 —— 0x55/0xAA/0x00/0xFF/0x0D/0x0A … 抓位序与帧错
  C.  ASCII 递增 —— 可打印区连续值
  D.  全 256 值  —— 0x00..0xFF 全覆盖, 抓"只在某个值出错"这类边界/位序问题
  E.  字节间隔   —— 不等回显, 直接压两字节的间隔, 量出"重新武装"到底要多久
  F.  连发吞吐   —— 不等回显连发 N 字节: 丢几个、是不是错位乱码、之后能否恢复
  G.  波特率容差 —— 主机偏移 -10%..+10%, 找真实容差窗口
  H.  噪声后恢复 —— break 拉低 / 错波特率垃圾灌进来, 之后链路还能不能用
  I.  长跑误码率 —— N 笔往返随机数据, 抓偶发错误

为什么必须"发一个等一个"
------------------------
  板上 devices/uart 的 RX 是**单次触发**: 每收一个字节都要重写 addr1=1 重新武装
  (uart-rx.v 状态 0 --req_addr=1--> 状态 1), 而重新武装发生在回显之后。所以连发
  的第二个字节必然被丢 —— E/F 不是在"等它出错", 而是把这个窗口量出来。

  更关键的是 uart-rx.v:66 等的是**电平** `if(!rx_s)` 而不是起始位**下降沿**:
  如果武装那一刻线正好停在某个低电平的数据位上, 它会把那个位置当成起始位,
  收出一串错位数据。E 的目的就是找出"隔多久之后武装才不会撞上上一帧的尾巴"。

  这两条都不是 bug 而是结构决定的, 所以 E/F 只在"最宽的间隔也失败""连发之后
  再也救不回来"这类**超出结构预期**的情况下才判 FAIL, 其余按测量值报告。

用法
----
  python3 host_test.py --port /dev/ttyUSB1
  python3 host_test.py --port /dev/ttyUSB1 --no-prompt    # 不按复位键
  python3 host_test.py --port /dev/ttyUSB1 --quick        # 跳过耗时小节
  python3 host_test.py --port /dev/ttyUSB1 --skip F,I     # 排除指定小节

  上台前建议先把 USB latency timer 调小, 否则每笔往返都被它拖住(默认 16 ms):
      echo 1 | sudo tee /sys/bus/usb-serial/devices/ttyUSB0/latency_timer
"""

import argparse
import random
import sys
import time

try:
    import serial
except ImportError:
    sys.exit("需要 pyserial:  pip install pyserial")


BANNER = b"MyRISC-32 UART OK\r\n"


# ===========================================================================
# 结果记录
# ===========================================================================
class Report:
    def __init__(self):
        self.checks = 0
        self.fails = 0

    def ok(self, msg):
        self.checks += 1
        print("[ ok ] " + msg)

    def fail(self, msg):
        self.checks += 1
        self.fails += 1
        print("[FAIL] " + msg)

    def warn(self, msg):
        print("[warn] " + msg)

    def info(self, msg):
        print("[info] " + msg)


# ===========================================================================
# 基础 IO
# ===========================================================================
def drain(ser, seconds):
    """固定时长读空并丢弃, 返回丢弃的字节数。

    不能只调 reset_input_buffer(): FT2232H 芯片内部还有一级 RX 缓冲, 那一级的
    积压要靠真正把数据读出来才清得掉, 否则会误判成"刚收到一大串"。

    按块读而不是逐字节: break 测试会在几百毫秒内灌出几千个 0x00, 逐字节 + 空转
    0.5 ms 的写法会读不过来。
    """
    t0 = time.perf_counter()
    n = 0
    while time.perf_counter() - t0 < seconds:
        c = ser.read(256)          # timeout=0 -> 有多少读多少, 立即返回
        if c:
            n += len(c)
        else:
            time.sleep(0.0005)
    return n


def read_exact(ser, n, timeout):
    """在 timeout 秒内尽量读满 n 字节, 返回实际读到的 bytes。"""
    buf = bytearray()
    t0 = time.perf_counter()
    while len(buf) < n and time.perf_counter() - t0 < timeout:
        c = ser.read(n - len(buf))
        if c:
            buf += c
        else:
            time.sleep(0.0005)
    return bytes(buf)


def read_until_idle(ser, max_n, idle, total):
    """读到 max_n 个字节, 或者连续 idle 秒没有新数据为止。

    连发测试用: 不能傻等满超时(那要等 2 秒), 但也不能读到 1 个就返回 ——
    要给它足够时间把该吐的都吐完, 才能看出"到底是丢了还是错位了"。
    """
    buf = bytearray()
    t0 = time.perf_counter()
    last = t0
    while len(buf) < max_n and time.perf_counter() - t0 < total:
        c = ser.read(max_n - len(buf))
        if c:
            buf += c
            last = time.perf_counter()
        elif time.perf_counter() - last > idle:
            break
        else:
            time.sleep(0.0005)
    return bytes(buf)


def hexs(b):
    return " ".join("%02X" % x for x in b) if b else "(无)"


def rt(ser, b, timeout):
    """一笔往返: 发一个字节, 等一个回显字节。返回 (收到的 bytes, 耗时秒)。

    发之前先清空输入缓冲 —— 上一笔超时留下的残字节会一直骗到下一笔。
    """
    ser.reset_input_buffer()
    t0 = time.perf_counter()
    ser.write(bytes([b]))
    ser.flush()
    got = read_exact(ser, 1, timeout)
    return got, time.perf_counter() - t0


def rt_ok(ser, b, timeout):
    return rt(ser, b, timeout)[0] == bytes([b])


# ===========================================================================
# 0 / A / A2 —— 链路自检、banner、复位回路
# ===========================================================================
def sec_banner(ser, R, args):
    print("")
    print("=== A. banner (验 TX 通路 + 波特率) ===")
    if args.no_prompt:
        ser.reset_input_buffer()
        print("(--no-prompt: 跳过 banner 校验)")
        return
    try:
        input("请按一下板上的 KEY1 (rst) 复位, 然后回车继续... ")
    except EOFError:
        pass
    buf = bytearray()
    t0 = time.perf_counter()
    while len(buf) < len(BANNER) and time.perf_counter() - t0 < 3.0:
        c = ser.read(len(BANNER) - len(buf))
        if c:
            buf += c
        else:
            time.sleep(0.0005)
    got = bytes(buf)
    if got == BANNER:
        R.ok("banner 正确: %r" % got)
    elif BANNER in got:
        R.ok("banner 正确 (前面有 %d 字节杂音)" % got.index(BANNER))
    else:
        R.fail("banner 不符")
        print("       收到: %r" % got)
        print("       期望: %r" % BANNER)
        if not got:
            print("       排查: 是否已 make just_run? 端口是否 %s? LED0 是否在慢闪?" % args.port)


def sec_reset_loop(ser, R, args):
    # 正确的外壳发完 banner 就停在 P_ARM 等字节, 一个字都不该再发。
    # 如果静默窗口里还在收数据, 说明外壳被反复复位 (每次复位重发 banner)。
    print("")
    print("=== A2. 复位回路探测 (静默 1 秒, 板子应该什么都不发) ===")
    n = drain(ser, 1.0)
    if n == 0:
        R.ok("静默 1 秒无数据 -> 外壳停在 P_ARM 等字节, 正常")
    elif n >= len(BANNER):
        R.fail("静默 1 秒收到 %d 字节 -> 外壳被反复复位 (每次复位重发 banner)" % n)
        print("       排查: 看 LED1 (pin 16) —— 它直接显示 rst 脚电平, 在闪就是这个脚不稳")
        print("       逻辑层已排除: FSM 里没有 P_ARM/P_ECHO 回到 banner 的路径,")
        print("                     综合后 rst_cnt/rst_hi 也确认是正确的下降计数器")
    else:
        R.warn("静默 1 秒收到 %d 字节 (少于一行 banner, 可能是残留回声)" % n)


def sec_link(ser, R, args):
    """链路自检 + 往返延迟。返回 False 表示链路是死的, 后面的小节不用跑了。"""
    print("")
    print("=== 0. 链路自检 + 往返延迟 ===")
    lat = []
    for _ in range(8):
        got, dt = rt(ser, 0x5A, args.echo_timeout)
        if got != b"\x5a":
            R.fail("链路自检失败: 发 0x5A 收到 %s" % hexs(got))
            print("       下面的小节全部跳过 —— 链路都没通, 测不出别的信息")
            return False
        lat.append(dt)
    lat.sort()
    med = lat[len(lat) // 2]
    R.ok("发-收 8 笔全部正确")
    R.info("往返延迟: 中位 %.2f ms (最小 %.2f / 最大 %.2f)"
           % (med * 1e3, lat[0] * 1e3, lat[-1] * 1e3))
    if med > 5e-3:
        R.warn("延迟偏大 (%.1f ms/笔) —— FT2232H 的 latency timer 多半还是默认 16 ms," % (med * 1e3))
        print("       后面的长跑会被它拖很久。先执行:")
        print("       echo 1 | sudo tee /sys/bus/usb-serial/devices/ttyUSB0/latency_timer")
    return True


# ===========================================================================
# B / C / D —— 值扫描
# ===========================================================================
def sweep(ser, R, name, seq, args, why=""):
    print("")
    print("=== %s (%d 字节, 逐字节发-等-收) ===" % (name, len(seq)))
    if why:
        print("     " + why)
    bad = []
    for b in seq:
        got, _ = rt(ser, b, args.echo_timeout)
        if got != bytes([b]):
            bad.append((b, got))
            drain(ser, 0.02)          # 出错后把残留清掉, 免得一路带偏
    if bad:
        R.fail("%d/%d 个字节回显错误" % (len(bad), len(seq)))
        for b, got in bad[:12]:
            print("       发 0x%02X  收到 %s" % (b, hexs(got)))
        if len(bad) > 12:
            print("       ... 还有 %d 个" % (len(bad) - 12))
    else:
        R.ok("%d 个字节全部原样回显" % len(seq))


def sec_all256(ser, R, args):
    sweep(ser, R, "D. 全 256 值 (0x00..0xFF)", list(range(256)), args,
          why="只在某个值出错 = 位序/边界问题; 全过 = RX 采样与移位没有值依赖")


# ===========================================================================
# E —— 两字节最小间隔
# ===========================================================================
# 为什么是"字节与字节的间隔"而不是"回显之后的间隔":
#   如果等回显到了再发, 主机的往返延迟(USB 至少几百 us, latency timer 没调的话
#   16 ms)本来就远大于板上的重新武装窗口 —— 那样量出来的永远是"没问题", 测不到
#   东西。真正要压的是"上一帧的停止位刚结束, 下一帧的起始位能多快跟上", 所以这里
#   写完第一个字节不等回显, 隔 d 微秒直接写第二个。
#   115200 下 1 个位时间 = 8.67 us, 1 个字节 = 10 位 = 86.7 us。
PAIR_GAPS_US = [0, 10, 20, 30, 40, 50, 60, 70, 80, 100, 120, 150, 200, 300, 500]


def sec_pair_gap(ser, R, args):
    print("")
    print("=== E. 两字节最小间隔 (发 0x5A, 不等回显, 隔 d 微秒接着发 0xA5) ===")
    bit_us = 1e6 / args.baud                 # 一个位时间(us); 一个字节 = 起始+8数据+停止 = 10 位
    print("     %d baud 下: 1 位 = %.2f us, 1 字节 = %.1f us" % (args.baud, bit_us, bit_us * 10))
    print("     目的: 量出单次触发 RX 的重新武装开销 —— 帧与帧之间至少要空多久")
    table = []
    for d_us in PAIR_GAPS_US:
        drain(ser, 0.15)                   # 每个间距点都从干净状态开始
        good = 0
        for _ in range(args.trials):
            ser.reset_input_buffer()
            ser.write(b"\x5a")
            ser.flush()
            if d_us:
                time.sleep(d_us * 1e-6)
            ser.write(b"\xa5")
            ser.flush()
            got = read_until_idle(ser, 4, 0.15, args.echo_timeout)
            if got == b"\x5a\xa5":
                good += 1
            else:
                drain(ser, 0.05)
        table.append((d_us, good))
        print("     间隔 %4d us (%5.1f 位) : %2d/%2d 两个都正确"
              % (d_us, d_us / bit_us, good, args.trials))

    full = [d for d, g in table if g == args.trials]
    if not full:
        R.fail("连 %d us 间隔都收不到两个正确回显 -> 不只是重新武装窗口的问题"
               % PAIR_GAPS_US[-1])
    elif full[0] == 0:
        R.ok("两字节完全背靠背也正确 -> 帧间没有最小间隔要求")
    else:
        R.info("两字节最小间隔 ≈ %d us (%.1f 个位时间 / %.2f 个字节时间)"
               % (full[0], full[0] / bit_us, full[0] / (bit_us * 10)))
        R.info("这就是单次触发 RX 的重新武装开销; 背靠背多字节帧结构上过不去")
    bad = [d for d, g in table if g != args.trials]
    if bad:
        R.info("会丢/错的间隔: " + ", ".join("%d us" % d for d in bad))


# ===========================================================================
# F —— 连发吞吐
# ===========================================================================
def sec_burst(ser, R, args):
    print("")
    print("=== F. 连发吞吐 (一次性连发 %d 字节, 不等回显) ===" % args.burst)
    n = args.burst
    seq = [0x30 + (i % 10) for i in range(n)]
    drain(ser, 0.2)
    t0 = time.perf_counter()
    ser.write(bytes(seq))
    ser.flush()
    got = read_until_idle(ser, n, 0.2, 2.0)
    dt = time.perf_counter() - t0
    R.info("连发 %d 字节, 只回来 %d 个回显 (%.1f ms)" % (n, len(got), dt * 1e3))

    if got == bytes(seq[:len(got)]):
        R.info("回显恰好是发送序列的有序前缀 -> 只是丢, 没有错位乱码 (符合单次触发的预期)")
    else:
        R.warn("回显不是发送序列的前缀 -> 丢字节之外还有错位/乱码")
        print("       发: %s" % hexs(bytes(seq)))
        print("       收: %s" % hexs(got))
        print("       原因: uart-rx.v:66 等的是电平不是下降沿, 上一帧尾部还在低电平时")
        print("             武装, 会把数据位当起始位。这正是新 DM 用 uart_rx_std_impl")
        print("             (半比特回验 + 停止位检查, 帧错直接丢) 的理由。")

    # 关键检查: 连发之后必须还能恢复 —— 打死了才是真问题
    drain(ser, 0.3)
    bad = [b for b in (0x11, 0x22, 0x33, 0x44) if not rt_ok(ser, b, args.echo_timeout)]
    if not bad:
        R.ok("连发之后链路仍逐字节正常 -> 没有被打死")
    else:
        R.fail("连发之后链路不再响应 (失败的字节: %s) -> 挂死了"
               % " ".join("%02X" % b for b in bad))
        drain(ser, 0.5)


# ===========================================================================
# G —— 波特率容差
# ===========================================================================
BAUD_OFFSETS = [-10, -5, -3, -2, -1, -0.5, 0, 0.5, 1, 2, 3, 5, 10]
BAUD_OFFSETS_QUICK = [-5, -2, 0, 2, 5]


def sec_baud(ser, R, args):
    print("")
    print("=== G. 波特率容差扫描 (板上实际 27MHz/234 = 115384.6 baud) ===")
    base = args.baud
    offs = BAUD_OFFSETS_QUICK if args.quick else BAUD_OFFSETS
    table = []
    for off in offs:
        rate = int(round(base * (1.0 + off / 100.0)))
        try:
            ser.baudrate = rate
        except Exception as e:                       # 有些平台不接受任意波特率
            R.warn("设 %d baud 失败 (%s), 跳过" % (rate, e))
            continue
        drain(ser, 0.1)
        good = 0
        for i in range(args.trials):
            b = (0x55, 0xAA, 0x5A, 0xA5)[i % 4]
            if rt_ok(ser, b, args.echo_timeout):
                good += 1
            else:
                drain(ser, 0.05)
        table.append((off, good))
        print("     偏移 %+6.1f %%  (%6d baud) : %2d/%2d 成功" % (off, rate, good, args.trials))
    ser.baudrate = base
    drain(ser, 0.2)

    full = [o for o, g in table if g == args.trials]
    if 0 not in full:
        R.fail("标称波特率 (偏移 0%%) 都不全通 -> 波特率本身有问题")
    else:
        R.ok("偏移 0% 全通")
        if full:
            R.info("全通窗口: %+.1f%% .. %+.1f%%" % (min(full), max(full)))
    if full and (min(full) > -1 or max(full) < 1):
        R.warn("容差窗口偏窄 (%+.1f%% .. %+.1f%%) —— 收发双方晶振误差叠加后余量不多"
               % (min(full), max(full)))

    # 波特率折腾完必须还能用
    if rt_ok(ser, 0x69, args.echo_timeout):
        R.ok("波特率折腾一圈后链路仍正常")
    else:
        R.fail("改回标称波特率后链路不响应")


# ===========================================================================
# H —— 噪声 / 断线后的恢复
# ===========================================================================
def sec_noise(ser, R, args):
    print("")
    print("=== H. 噪声/断线后的恢复 ===")

    # H1: BREAK —— 把线连续拉低。uart-rx 把它当成一串全 0 的帧, 会吐一串 0x00。
    #     POSIX 的 tcsendbreak 把时长量化成 0.25 s, 所以这里给 0.25。
    drain(ser, 0.2)
    try:
        ser.send_break(duration=0.25)
        n = drain(ser, 0.6)
        R.info("break (线拉低 ~0.25 s) 期间/之后清掉 %d 字节 (被当成连续 0x00 帧吐出来)" % n)
        if rt_ok(ser, 0x5A, args.echo_timeout):
            R.ok("break 之后仍能正常回显")
        else:
            R.fail("break 之后回显异常 -> 接收端没从「线一直被拉低」的状态里恢复")
            drain(ser, 0.4)
    except Exception as e:
        R.warn("send_break 不被支持 (%s), 跳过 H1" % e)

    # H2: 用错误波特率灌垃圾 —— 板上收到的是帧错数据, 之后必须还能用
    drain(ser, 0.2)
    try:
        ser.baudrate = 300000
        ser.write(b"\xa5\x5a\xff\x00\xf0\x0f")
        ser.flush()
        time.sleep(0.05)
        ser.baudrate = args.baud
    except Exception as e:
        R.warn("改波特率失败 (%s), 跳过 H2" % e)
        ser.baudrate = args.baud
    drain(ser, 0.4)
    if rt_ok(ser, 0x3C, args.echo_timeout):
        R.ok("错波特率垃圾之后仍能正常回显")
    else:
        R.fail("错波特率垃圾之后回显异常")
        drain(ser, 0.4)

    # H3: 复位后不能带着旧状态 —— 只做提醒, 需要人工按键
    print("     (若板上有 KEY1: 复位一次后应重新发 banner, 再回到逐字节回显)")


# ===========================================================================
# I —— 长跑误码率
# ===========================================================================
def sec_longrun(ser, R, args):
    print("")
    print("=== I. 长跑误码率 (%d 笔往返, 随机数据) ===" % args.long)
    rnd = random.Random(0x1234)
    bad = []
    t0 = time.perf_counter()
    for i in range(args.long):
        b = rnd.randrange(256)
        got, _ = rt(ser, b, args.echo_timeout)
        if got != bytes([b]):
            bad.append((i, b, got))
            drain(ser, 0.02)
    dt = time.perf_counter() - t0
    rate = len(bad) / float(args.long) * 100.0
    R.info("耗时 %.1f s (%.2f ms/笔)" % (dt, dt / args.long * 1e3))
    if not bad:
        R.ok("%d 笔全部正确 (误码率 0)" % args.long)
    else:
        R.fail("%d/%d 笔错误 (误码率 %.2f%%)" % (len(bad), args.long, rate))
        for i, b, got in bad[:10]:
            print("       第 %d 笔: 发 0x%02X 收到 %s" % (i, b, hexs(got)))
        if len(bad) > 10:
            print("       ... 还有 %d 笔" % (len(bad) - 10))
        if len(bad) / float(args.long) < 0.02:
            print("       零星错误优先查: USB latency timer、主机侧是否有丢读、")
            print("                       FT2232H 内部缓冲是否溢出 (长跑时读得够快吗)")


# ===========================================================================
def main():
    ap = argparse.ArgumentParser(description="devices/uart 上板测试 (加强版)")
    ap.add_argument("--port", default="/dev/ttyUSB1",
                    help="FT2232H 的 UART 通道 (JTAG 是 ttyUSB0, UART 是 ttyUSB1)")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--echo-timeout", type=float, default=1.0,
                    help="单个字节回显的等待上限(秒)")
    ap.add_argument("--no-prompt", action="store_true",
                    help="不提示按 KEY1 (此时不校验 banner)")
    ap.add_argument("--trials", type=int, default=12,
                    help="E/G 每个采样点的重复次数")
    ap.add_argument("--burst", type=int, default=16,
                    help="F 连发的字节数")
    ap.add_argument("--long", type=int, default=500,
                    help="I 长跑的往返笔数")
    ap.add_argument("--skip", default="",
                    help="逗号分隔, 跳过的节: A,A2,B,C,D,E,F,G,H,I")
    ap.add_argument("--quick", action="store_true",
                    help="跳过 I 长跑, 并缩小 G 的扫描范围")
    args = ap.parse_args()

    skip = set(s.strip().upper() for s in args.skip.split(",") if s.strip())
    if args.quick:
        skip.add("I")

    ser = serial.Serial(args.port, args.baud, timeout=0)
    R = Report()

    try:
        print("端口 %s @ %d baud" % (args.port, args.baud))
        if args.quick:
            print("(--quick: 跳过 I, G 只扫 %s)" % BAUD_OFFSETS_QUICK)

        # 清掉开机以来的积压
        n = drain(ser, 1.5)
        print("清空积压: 丢弃 %d 字节" % n)

        sec_banner(ser, R, args)            # A
        sec_reset_loop(ser, R, args)        # A2

        if not sec_link(ser, R, args):      # 0 (+ 死链路的早退)
            print("")
            print("###### host_test: FAIL  (%d 项失败 / %d 项检查) ######" % (R.fails, R.checks))
            return 1

        plan = [
            ("B",  lambda: sweep(ser, R, "B. 对抗位图案",
                                 [0x55, 0xAA, 0x00, 0xFF, 0x01, 0x80, 0x7F, 0x0D, 0x0A], args,
                                 why="0x55/0xAA 是位序的照妖镜; 0x0D/0x0A 会被终端吞掉, 看的是字节不是屏")),
            ("C",  lambda: sweep(ser, R, "C. 可打印 ASCII 递增", list(range(0x20, 0x7F)), args)),
            ("D",  lambda: sec_all256(ser, R, args)),
            ("E",  lambda: sec_pair_gap(ser, R, args)),
            ("F",  lambda: sec_burst(ser, R, args)),
            ("G",  lambda: sec_baud(ser, R, args)),
            ("H",  lambda: sec_noise(ser, R, args)),
            ("I",  lambda: sec_longrun(ser, R, args)),
        ]
        for name, fn in plan:
            if name in skip:
                print("")
                print("=== %s. (--skip 跳过) ===" % name)
                continue
            fn()

        print("")
        if R.fails == 0:
            print("###### host_test: PASS  (%d 项检查) ######" % R.checks)
            return 0
        print("###### host_test: FAIL  (%d 项失败 / %d 项检查) ######" % (R.fails, R.checks))
        return 1

    finally:
        ser.close()


if __name__ == "__main__":
    sys.exit(main())
