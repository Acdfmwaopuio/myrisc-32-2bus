#!/usr/bin/env python3
"""mk_testimg.py -- 造几张 FAT32 测试镜像，给 test_fat32_host.c 用

    python3 devices/sd-spi/mk_testimg.py /tmp/fat32img

为什么要造而不是 dump 真卡
--------------------------
  真卡只有一张、内容随时会变（比如往上面拷 main.exe），而测试要能反复跑、
  能复现出"多扇区簇""碎片文件""分区表空的""文件不存在"这些边角。
  基准镜像（real）的**几何数字全部照抄真卡**（那张 240MB 的 TF 卡），
  所以它同时是"真实布局"的回归。

  唯一的替代办法是 `dd if=/dev/sdd`，那要 sudo/root —— 测试不该依赖这个。

四张镜像
--------
  real    空分区表（四项全 0，只有 0x55AA）+ 卷在 2048，1 扇区/簇
          —— 真卡就长这样，mount 必须靠"兜底 2048"那条路
  parted  正常的 MBR 分区表（type 0x0C @2048）—— mount 走分区表那条路
  super   没有分区表，VBR 就在 LBA 0；4 扇区/簇；文件**故意打碎**
  absent  MBR 正常但根目录里没有 MAIN.EXE

  super 那张是为了覆盖 fat32.h 里最容易写错的两处：一簇 > 1 扇区（老代码
  只读了每簇的第一个扇区）和簇链不连续。
"""
import os
import struct
import sys

SEC = 512

# 真卡的几何（从 PC 上 dump 出来的 BPB 解析得到）
REAL = dict(
    vol_lba=2048,
    total=487380,
    reserved=32,
    nfat=2,
    fatsz=3749,
    spc=1,
    root_clu=2,
    oem=b"mkfs.fat",
    volid=0x1E11D512,
)


class Fat32:
    def __init__(self, path, vol_lba, total, reserved, nfat, fatsz, spc,
                 root_clu=2, oem=b"mkfs.fat", volid=0x1E11D512, mbr="empty"):
        self.path = path
        self.vol = vol_lba
        self.total = total
        self.reserved = reserved
        self.nfat = nfat
        self.fatsz = fatsz
        self.spc = spc
        self.root_clu = root_clu
        self.oem = oem
        self.volid = volid
        self.mbr = mbr              # "empty" | "part" | "none"
        self.data = vol_lba + reserved + nfat * fatsz
        self.club = spc * SEC
        self.fat = {}               # 簇号 -> 值
        self.fat[0] = 0x0FFFFFF8
        self.fat[1] = 0x0FFFFFFF
        self.next_free = root_clu
        self.used = set()
        self.img = bytearray()

    # ---- 布局 ----
    def off(self, lba):
        return lba * SEC

    def clu_off(self, clu):
        return self.off(self.data + (clu - 2) * self.spc)

    def alloc(self, n):
        """分配 n 个**故意不连续**的簇（先跳着拿，模拟碎片）"""
        out = []
        c = self.next_free
        step = 3 if n > 1 else 1
        while len(out) < n:
            if c not in self.used and c != self.root_clu and c >= 2:
                out.append(c)
                self.used.add(c)
            c += step
            if c > 0x0FFFFFF0:
                c = self.root_clu + 1
        self.next_free = max(out) + 1
        for i in range(len(out) - 1):
            self.fat[out[i]] = out[i + 1]
        self.fat[out[-1]] = 0x0FFFFFFF
        return out

    # ---- 内容 ----
    def name11(self, name):
        base, _, ext = name.partition(".")
        return base.upper().ljust(8)[:8].encode() + ext.upper().ljust(3)[:3].encode()

    def add_file(self, name, data, attr=0x20, first_clu=None):
        if not data:
            clus = []
        else:
            n = (len(data) + self.club - 1) // self.club
            clus = self.alloc(n)
        for i, c in enumerate(clus):
            chunk = data[i * self.club:(i + 1) * self.club]
            self.put(self.clu_off(c), chunk)
        return dict(name=self.name11(name), attr=attr, size=len(data),
                    clu=(clus[0] if clus else 0))

    def put(self, off, b):
        need = off + len(b)
        if need > len(self.img):
            self.img.extend(b"\x00" * (need - len(self.img)))
        self.img[off:off + len(b)] = b

    # ---- 写出 ----
    def build(self):
        self.put(0, b"\x00" * SEC)
        if self.mbr == "part":
            ent = (b"\x00" + b"\xfe\xff\xff" + b"\x0c" + b"\xfe\xff\xff"
                   + struct.pack("<II", self.vol, self.total - self.vol))
            self.put(446, ent)
        if self.mbr != "none":
            self.put(510, b"\x55\xaa")

        # VBR
        vbr = bytearray(SEC)
        vbr[0:3] = b"\xeb\x58\x90"
        vbr[3:11] = self.oem.ljust(8)[:8]
        struct.pack_into("<H", vbr, 0x0B, SEC)
        vbr[0x0D] = self.spc
        struct.pack_into("<H", vbr, 0x0E, self.reserved)
        vbr[0x10] = self.nfat
        struct.pack_into("<H", vbr, 0x11, 0)          # RootEntCnt (FAT32: 0)
        struct.pack_into("<H", vbr, 0x13, 0)          # TotSec16
        vbr[0x15] = 0xF8
        struct.pack_into("<H", vbr, 0x16, 0)          # FATSz16
        struct.pack_into("<H", vbr, 0x18, 60)
        struct.pack_into("<H", vbr, 0x1A, 8)
        struct.pack_into("<I", vbr, 0x1C, self.vol)   # HiddSec
        struct.pack_into("<I", vbr, 0x20, self.total)
        struct.pack_into("<I", vbr, 0x24, self.fatsz)
        struct.pack_into("<I", vbr, 0x2C, self.root_clu)
        struct.pack_into("<H", vbr, 0x30, 1)          # FSInfo
        struct.pack_into("<H", vbr, 0x32, 6)          # BkBoot
        vbr[0x40] = 0x80
        vbr[0x42] = 0x29
        struct.pack_into("<I", vbr, 0x43, self.volid)
        vbr[0x47:0x52] = b"NO NAME    "
        vbr[0x52:0x5A] = b"FAT32   "
        vbr[510] = 0x55
        vbr[511] = 0xAA
        # 签名要写进 vbr 这个 bytearray 里，不能单独 put()
        # —— 那样会被这一整块 put 覆盖掉（第一版就是这么错的，
        # 于是 VBR 的 55AA 是 0000，mount 全部失败）。
        self.put(self.off(self.vol), bytes(vbr))

        # FSInfo
        fs = bytearray(SEC)
        struct.pack_into("<I", fs, 0, 0x41615252)
        struct.pack_into("<I", fs, 484, 0x61417272)
        struct.pack_into("<I", fs, 488, 0xFFFFFFFF)
        struct.pack_into("<I", fs, 492, 0xFFFFFFFF)
        struct.pack_into("<I", fs, 508, 0xAA550000)
        self.put(self.off(self.vol + 1), bytes(fs))

    def finish(self, entries):
        self.build()
        # 根目录
        root = bytearray(self.club)
        for i, e in enumerate(entries):
            o = i * 32
            root[o:o + 11] = e["name"]
            root[o + 11] = e["attr"]
            struct.pack_into("<H", root, o + 20, (e["clu"] >> 16) & 0xFFFF)
            struct.pack_into("<H", root, o + 26, e["clu"] & 0xFFFF)
            struct.pack_into("<I", root, o + 28, e["size"])
        self.put(self.clu_off(self.root_clu), bytes(root))
        if self.root_clu not in self.fat:
            self.fat[self.root_clu] = 0x0FFFFFFF

        # FAT
        # ⚠ 只写**用到的**那几个表项，不要 materialize 整张 FAT：一张
        #   3749 扇区的 FAT 是 1.9MB，两份就是 3.8MB，而实际用到的簇不到
        #   十个。镜像落在 tmpfs 上，白写就是白占 RAM。
        for k in range(self.nfat):
            base = self.off(self.vol + self.reserved + k * self.fatsz)
            for c, v in self.fat.items():
                self.put(base + c * 4, struct.pack("<I", v))

        # 补到文件末尾（稀疏文件，只有写过的块才占空间）
        with open(self.path, "wb") as f:
            f.write(self.img)
            f.truncate(self.off(self.vol + self.total))
        return self


def mainexe(n):
    """确定性的内容：字节 i = (0xC0 + i) & 0xFF"""
    return bytes((0xC0 + i) & 0xFF for i in range(n))


def main(outdir):
    os.makedirs(outdir, exist_ok=True)
    made = []

    for tag, mbr in (("real", "empty"), ("parted", "part")):
        f = Fat32(os.path.join(outdir, tag + ".img"), mbr=mbr, **REAL)
        rd = f.add_file("README.TXT", b"hello world!\n")
        ex = f.add_file("MAIN.EXE", mainexe(156))
        f.finish([rd, ex])
        made.append(tag + ".img")

    # super：VBR 在 0、4 扇区/簇、文件打碎、大小不是簇的整数倍
    f = Fat32(os.path.join(outdir, "super.img"), vol_lba=0, total=40960,
              reserved=8, nfat=2, fatsz=200, spc=4, mbr="none")
    rd = f.add_file("README.TXT", b"hello world!\n")
    ex = f.add_file("MAIN.EXE", mainexe(5000))     # 5000 = 2048*2 + 904
    f.finish([rd, ex])
    made.append("super.img")

    # absent：分区表正常、能 mount，但根目录里没有 MAIN.EXE
    f = Fat32(os.path.join(outdir, "absent.img"), mbr="part", **REAL)
    rd = f.add_file("README.TXT", b"hello world!\n")
    f.finish([rd])
    made.append("absent.img")

    print("生成于 %s：" % outdir)
    for m in made:
        p = os.path.join(outdir, m)
        print("  %-12s %9d 字节（稀疏）" % (m, os.path.getsize(p)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else "/tmp/fat32img"))
