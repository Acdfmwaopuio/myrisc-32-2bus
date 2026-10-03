#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""i2c_probe.py -- 用 DM 直接位翻转 GPIO 来扫 I2C 总线（找 MPU6050）

    python3 tops/dbg/i2c_probe.py                     # 自动试两种 SCL/SDA 分配
    python3 tops/dbg/i2c_probe.py --scl 1 --sda 2     # 指定 gpio 位
    python3 tops/dbg/i2c_probe.py --dump              # 顺便读一次加速度/陀螺寄存器

为什么走"主机位翻转"这条路
--------------------------
    DM 现在内存和 MMIO 平等（见 dbg_host.py 文件头），所以主机可以直接
    LB/SB 0xFFFF_F800/0xFFFF_F804 去驱 ODR、读 IDR —— 于是**不用写 CPU 程序、
    不用重新综合、不用烧板**就能验证：
        * MPU6050 到底接在哪两根脚上；
        * 从机地址是 0x68 还是 0x69（AD0）；
        * WHO_AM_I(0x75) 读回来是不是 0x68。
    这是"先打通真实从机"最短的一条路。等这条通了，再把同样的时序写进
    CPU 程序（用用户串口交互），出问题时就能确定"电气/接线是对的，错在程序"。

    ⚠ 主机每笔 LB/SB 是"串口一帧"的量级（~0.5ms），所以这里产生的 SCL
      只有 ~百 Hz 量级。I2C **没有最低时钟频率**，从机照样认；但这也意味着
      本脚本**不能**用来验时序余量，只能验接线与协议。

I2C 电气前提（本板已经确认过）
------------------------------
    tops/dbg/dbg.cst 里 8 根 gpio **全部 PULL_MODE=NONE**（没有内部上拉）。
    实测 ODR=0xFF 释放后 IDR=0x06 —— 只有 gpio[1]/gpio[2] 被**外部**拉高，
    即 SDA/SCL 的上拉来自 MPU6050 模块自带的电阻（GY-521 一般是 4.7k）。
    如果换一块没有上拉的从机板，必须自己外接 2 个上拉电阻，否则两根线永远
    读到 0，本脚本会报"总线被占住（SCL/SDA 拉不上去）"。

GPIO 寄存器（devices/gpio_reg.v）
--------------------------------
    0xFFFF_F800  ODR  写 0 = 强拉低，写 1 = 释放（准双向/开漏）
    0xFFFF_F804  IDR  引脚真实电平，**已过两级同步**
    位号 -> 引脚：0=79 1=86 2=49 3=55 4=48 5=51 6=54 7=56
"""

import argparse
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from dbg_host import Dbg, ST_OK, st_name            # noqa: E402

GPIO_ODR = 0xFFFF_F800
GPIO_IDR = 0xFFFF_F804

PINS = [79, 86, 49, 55, 48, 51, 54, 56]
PNAME = ["WS2812 DIN", "排针", "排针", "I2S_WS",
         "LCD_DEN", "排针", "I2S_DIN", "I2S_BCLK"]

MPU_ADDR = 0x68
MPU_WHOAMI = 0x75


class BusError(Exception):
    pass


class I2CBB(object):
    """DM 位翻转 I2C。SCL/SDA 都是开漏：写 0 拉低、写 1 释放。"""

    def __init__(self, d, scl, sda, delay=0.0002, verbose=False):
        self.d = d
        self.scl = scl
        self.sda = sda
        self.delay = delay
        self.verbose = verbose
        self.odr = 0xFF               # 先全释放
        self._wr_odr()

    # ---- 底层 ----------------------------------------------------------
    def _wr_odr(self):
        st, _, _ = self.d.sb(GPIO_ODR, self.odr)
        if st != ST_OK:
            raise BusError("写 ODR 失败：%s" % st_name(st))

    def _set(self, bit, val):
        if val:
            self.odr |= (1 << bit)
        else:
            self.odr &= ~(1 << bit)
        self._wr_odr()

    def scl_set(self, v):
        self._set(self.scl, v)

    def sda_set(self, v):
        self._set(self.sda, v)

    def sda_get(self):
        st, v, _ = self.d.lb(GPIO_IDR)
        if st != ST_OK:
            raise BusError("读 IDR 失败：%s" % st_name(st))
        return (v >> self.sda) & 1

    def _dly(self):
        if self.delay:
            time.sleep(self.delay)

    # ---- 总线条件 ------------------------------------------------------
    def idle(self):
        self.sda_set(1)
        self.scl_set(1)
        self._dly()

    def check_free(self):
        """两根线都该能由外部上拉读到 1，否则总线被占住/没上拉"""
        self.sda_set(1)
        self.scl_set(1)
        self._dly()
        sda = self.sda_get()
        scl = self.sda_get()  # 占位，真正的 SCL 读在下面
        st, v, _ = self.d.lb(GPIO_IDR)
        scl = (v >> self.scl) & 1
        return sda, scl

    def start(self):
        self.sda_set(1)
        self.scl_set(1)
        self._dly()
        self.sda_set(0)
        self._dly()
        self.scl_set(0)
        self._dly()

    def stop(self):
        self.sda_set(0)
        self.scl_set(1)
        self._dly()
        self.sda_set(1)
        self._dly()

    def wbit(self, b):
        self.sda_set(1 if b else 0)
        self._dly()
        self.scl_set(1)
        self._dly()
        self.scl_set(0)
        self._dly()

    def rbit(self):
        self.sda_set(1)               # 释放，交给从机
        self._dly()
        self.scl_set(1)
        self._dly()
        v = self.sda_get()
        self.scl_set(0)
        self._dly()
        return v

    # ---- 字节 ----------------------------------------------------------
    def wbyte(self, b):
        """返回 True = 从机 ACK"""
        for i in range(7, -1, -1):
            self.wbit((b >> i) & 1)
        return self.rbit() == 0

    def rbyte(self, ack):
        v = 0
        for _ in range(8):
            v = (v << 1) | self.rbit()
        self.wbit(0 if ack else 1)    # 0 = ACK（还要继续读），1 = NACK（最后一个）
        return v

    # ---- 事务 ----------------------------------------------------------
    def write(self, addr, mem, data):
        self.start()
        if not self.wbyte((addr << 1) | 0):
            self.stop()
            return False
        ok = self.wbyte(mem)
        for b in data:
            ok = self.wbyte(b) and ok
        self.stop()
        return ok

    def read(self, addr, mem, n):
        self.start()
        if not self.wbyte((addr << 1) | 0):
            self.stop()
            return None
        if not self.wbyte(mem):
            self.stop()
            return None
        self.start()                                   # repeated start
        if not self.wbyte((addr << 1) | 1):
            self.stop()
            return None
        out = []
        for i in range(n):
            out.append(self.rbyte(i != n - 1))         # 最后一个回 NACK
        self.stop()
        return out

    def probe(self, addr):
        self.start()
        ack = self.wbyte((addr << 1) | 0)
        self.stop()
        return ack


def try_pins(d, scl, sda, do_dump):
    print("---- 试 SCL=gpio[%d]/pin%d  SDA=gpio[%d]/pin%d ----"
          % (scl, PINS[scl], sda, PINS[sda]))
    try:
        bus = I2CBB(d, scl, sda)
    except BusError as e:
        print("  总线初始化失败：%s" % e)
        return None

    sda_lvl, scl_lvl = bus.check_free()
    if not (sda_lvl and scl_lvl):
        print("  ⚠ 空闲时 SDA=%d SCL=%d（期望都=1）：上拉缺失或总线被从机占住"
              % (sda_lvl, scl_lvl))
    else:
        print("  空闲电平 SDA=1 SCL=1（上拉 OK）")

    found = []
    for a in range(0x08, 0x78):
        try:
            if bus.probe(a):
                found.append(a)
        except BusError as e:
            print("  扫描中断：%s" % e)
            return None
    if found:
        print("  扫描到从机地址：%s" % " ".join("0x%02x" % a for a in found))
    else:
        print("  没扫到任何从机")
        return None

    if MPU_ADDR in found:
        w = bus.read(MPU_ADDR, MPU_WHOAMI, 1)
        if w:
            print("  MPU6050 WHO_AM_I(0x75) = 0x%02x %s"
                  % (w[0], "✔ 正确" if w[0] == 0x68 else "✘ 期望 0x68"))
    if do_dump and found:
        a = MPU_ADDR if MPU_ADDR in found else found[0]
        if bus.write(a, 0x6B, [0x00]) is not None:
            pass
        time.sleep(0.05)
        raw = bus.read(a, 0x3B, 14)
        if raw:
            ax = (raw[0] << 8) | raw[1]
            ay = (raw[2] << 8) | raw[3]
            az = (raw[4] << 8) | raw[5]
            tp = (raw[6] << 8) | raw[7]
            gx = (raw[8] << 8) | raw[9]
            gy = (raw[10] << 8) | raw[11]
            gz = (raw[12] << 8) | raw[13]
            s = lambda v: v - 0x10000 if v & 0x8000 else v
            print("  ACCEL  x=%6d y=%6d z=%6d" % (s(ax), s(ay), s(az)))
            print("  TEMP   %6.2f C" % (s(tp) / 340.0 + 36.53))
            print("  GYRO   x=%6d y=%6d z=%6d" % (s(gx), s(gy), s(gz)))
            print("  原始   0x3B.. = %s" % " ".join("%02x" % b for b in raw))
        else:
            print("  读 0x3B 失败")
    return bus


def main():
    ap = argparse.ArgumentParser(description="DM 位翻转 I2C 探测（MPU6050）")
    ap.add_argument("--port", default="/dev/ttyUSB1")
    ap.add_argument("--scl", type=int, default=None, help="gpio 位号（0-7）")
    ap.add_argument("--sda", type=int, default=None, help="gpio 位号（0-7）")
    ap.add_argument("--dump", action="store_true", help="顺便读一次加速度/陀螺/温度")
    ap.add_argument("--resume", action="store_true", help="探测完恢复 CPU 运行")
    args = ap.parse_args()

    d = Dbg(args.port, 115200, 10, False)
    d.drain(0.3)
    st, dat, _ = d.ping()
    if st != ST_OK:
        sys.exit("链路不通：%s" % st_name(st))
    d.halt()

    cands = []
    if args.scl is not None and args.sda is not None:
        cands = [(args.scl, args.sda)]
    elif args.scl is not None or args.sda is not None:
        sys.exit("--scl 和 --sda 要么都给，要么都不给")
    else:
        # 实测有外部上拉的正是 gpio[1]/gpio[2]，两种分配都试一遍
        cands = [(1, 2), (2, 1)]

    ok = None
    for scl, sda in cands:
        ok = try_pins(d, scl, sda, args.dump)
        if ok:
            break
        print()

    if args.resume:
        d.resume()
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
