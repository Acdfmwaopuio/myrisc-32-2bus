#!/usr/bin/env python3
import os
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, os.path.join(ROOT, "tops", "dbg"))

import serial						# noqa: E402
from dbg_host import Dbg				# noqa: E402

DM_PORT   = os.environ.get("DM_PORT", "/dev/ttyUSB1")
USER_PORT = os.environ.get("USER_PORT", "/dev/ttyUSB2")

CLEANSE = (
    (0xFFFFF000, 0x00),
    (0xFFFFF004, 0x00),
    (0xFFFFF00C, 0xFF),
    (0xFFFFEC00, 0x00),
    (0xFFFFEC10, 0x00),
)


def cleanse():
    d = Dbg(DM_PORT, 115200, 10, False)
    d.halt()
    for addr, val in CLEANSE:
        d.sb(addr, val)
    d.resume()
    print("[2/4] 外设已清（DM RESET 不复位外设，见文件头）")


def holders(port):
    try:
        out = subprocess.run(["lsof", "-t", port],
                             capture_output=True, text=True).stdout
    except (FileNotFoundError, OSError):
        return []
    pids = []
    for tok in out.split():
        try:
            pid = int(tok)
        except ValueError:
            continue
        if pid != os.getpid():
            pids.append(pid)
    return pids


def signal_all(pids, sig):
    for pid in pids:
        try:
            os.kill(pid, sig)
        except OSError:
            pass


def download(hexfile):
    r = subprocess.run(
        [sys.executable, os.path.join(ROOT, "tops", "dbg", "dbg_host.py"),
         "--prog", hexfile, "--secs", "1"],
        capture_output=True, text=True, timeout=180, cwd=ROOT)
    tail = [l for l in r.stdout.splitlines() if "PASS" in l or "FAIL" in l]
    print("[3/4] 下载 %s: %s" % (hexfile, " | ".join(tail[-2:]) or "(无 PASS/FAIL)"))
    if r.returncode != 0 or any("FAIL" in l for l in tail):
        print(r.stdout[-2000:], r.stderr[-2000:])
        sys.exit(1)


def capture(u, secs):
    print("[4/4] --- %s @115200, %s 秒 ---" % (USER_PORT, secs))
    t0 = time.time()
    buf = b""
    while time.time() - t0 < secs:
        n = u.in_waiting
        if n:
            buf += u.read(n)
        else:
            time.sleep(0.05)
    for line in buf.decode("ascii", "replace").splitlines():
        line = line.rstrip()
        if line:
            print("  " + line)
    return buf


def main():
    hexfile = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "build", "blink2.hex")
    secs = float(sys.argv[2]) if len(sys.argv) > 2 else 15.0
    if not os.path.isabs(hexfile):
        hexfile = os.path.join(os.getcwd(), hexfile)
    if not os.path.exists(hexfile):
        print("找不到 %s —— 先跑 bash threads/build.sh" % hexfile)
        sys.exit(2)

    busy = holders(USER_PORT)
    if busy:
        print("[1/4] 暂停占用 %s 的进程 %s（跑完恢复，不 kill）"
              % (USER_PORT, " ".join(str(p) for p in busy)))
        signal_all(busy, signal.SIGSTOP)

    u = None
    try:
        # 先把口开好：程序在 RESET 那一刻就开始打了，开晚了会漏掉开头
        u = serial.Serial(USER_PORT, 115200, timeout=0.2)
        u.reset_input_buffer()
        cleanse()
        download(hexfile)
        capture(u, secs)
    finally:
        if u is not None:
            u.close()
        if busy:
            signal_all(busy, signal.SIGCONT)
            print("[done] 已恢复 " + " ".join(str(p) for p in busy))


if __name__ == "__main__":
    main()
