#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""dbg_ui_test.py -- myrisc32-none-abi-dbg.py 的 UI 行为测试（pty 驱动）

    python3 tops/dbg/dbg_ui_test.py          # 0 = 全过
    python3 tops/dbg/dbg_ui_test.py -v       # 失败时打印完整原始输出

为什么要有它
------------
Tab 补全、候选列表的排版这类东西**只能看终端里的实际表现**，单元测试碰不到：
补全器返回什么、readline 拿哪个区域去替换、最后屏幕上出现什么，是三件事。

所以这里用 `pty.fork()` 开一个**真终端**跑被测程序，把按键喂进去、把屏幕
内容读回来判断。

**不需要板子。** 被测进程用 `--no-connect` 起 —— 补全和排版全是主机侧行为，
跟有没有 DM、有没有比特流无关。（`--no-connect` 的离线模式就是为了这件事
才从"空壳"改成真替身的。）

判据怎么设计（这是本文件最要紧的部分）
--------------------------------------
只用"**只有正确答案才可能出现的字符串**"，而且尽量配一条**反向断言**：

  * 探针文件只放在被测目录里、**不在当前目录** —— 它出现就证明补全真的
    按那个路径去找了；
  * 反向断言"不许出现只在当前目录的文件名" —— 专门防"忽略路径前缀、
    退化成列当前目录"。这个退化真发生过（readline 默认把 '/' 当词边界），
    没有反向断言的时候它看起来"也算列出了东西"。

探针由本脚本**自己建、自己删**（放在 gitignore 的 build/ 下）。靠手工维护
磁盘上的探针文件是行不通的 —— 实测踩过：上一轮清理把探针删了，下轮就假失败。
"""

import argparse
import glob
import os
import pty
import select
import shutil
import signal
import struct
import sys
import tempfile
import termios
import time

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(HERE, "myrisc32-none-abi-dbg.py")

# 探针（都在 build/ 下，build/ 已被 .gitignore 忽略）
BUILD = os.path.join(HERE, "build")
PROBE_FILE = os.path.join(BUILD, "zz_tab_probe.hex")       # 单匹配用
PROBE_DIR = os.path.join(BUILD, "zzprobe_dir")             # 多匹配/列目录用
PROBE_DIR_FILES = ("a.vvp", "b.vvp", "bad.s")

# 给子进程一个固定的终端尺寸，免得列数随调用者的终端宽度变
WIN_ROWS, WIN_COLS = 24, 80

# 子进程用独立的 HOME：否则被测程序退出时会往用户的 ~/.myrisc32-dbg-history
# 里写进一堆测试按键。HISTORY 是模块导入时按 $HOME 算的，所以改环境变量有效。
TMP_HOME = None


# ---------------------------------------------------------------- 探针
def make_probes():
    os.makedirs(BUILD, exist_ok=True)
    os.makedirs(PROBE_DIR, exist_ok=True)
    with open(PROBE_FILE, "w") as f:
        f.write("@00000000\n01\n")
    for n in PROBE_DIR_FILES:
        open(os.path.join(PROBE_DIR, n), "w").close()


def drop_probes():
    try:
        os.unlink(PROBE_FILE)
    except OSError:
        pass
    shutil.rmtree(PROBE_DIR, ignore_errors=True)


# ---------------------------------------------------------------- pty 驱动
def spawn():
    pid, fd = pty.fork()
    if pid == 0:                                  # 子进程
        try:
            os.chdir(HERE)                        # 与用户实际用法一致：在 tops/dbg/ 里跑
            os.environ["TERM"] = "xterm"
            if TMP_HOME:
                os.environ["HOME"] = TMP_HOME
            os.execvp("python3", ["python3", TOOL, "--no-connect"])
        except Exception:
            pass
        os._exit(1)
    # 固定窗口尺寸，让排版可复现
    try:
        import fcntl
        fcntl.ioctl(fd, termios.TIOCSWINSZ,
                    struct.pack("HHHH", WIN_ROWS, WIN_COLS, 0, 0))
    except Exception:
        pass
    return pid, fd


def drain(fd, secs):
    out = b""
    end = time.time() + secs
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.05)
        if not r:
            continue
        try:
            d = os.read(fd, 8192)
        except OSError:
            break
        if not d:
            break
        out += d
    return out


def reap(pid, timeout=3.0):
    end = time.time() + timeout
    while time.time() < end:
        p, _ = os.waitpid(pid, os.WNOHANG)
        if p:
            return
        time.sleep(0.05)
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.kill(pid, sig)
        except ProcessLookupError:
            break
        time.sleep(0.1)
    try:
        os.waitpid(pid, 0)
    except ChildProcessError:
        pass


# ---------------------------------------------------------------- 用例
def case(name, keys, expect, forbid=(), verbose=False):
    """跑一个用例。keys 是逐次写进去的按键串；expect/forbid 是子串断言。"""
    pid, fd = spawn()
    try:
        out = drain(fd, 2.0)                      # 离线启动很快，2 秒足够
        for k in keys:
            os.write(fd, k.encode())
            out += drain(fd, 0.8)
        ok = (all(e.encode() in out for e in expect)
              and not any(f.encode() in out for f in forbid))
        print("  %-48s %s" % (name, "PASS" if ok else "FAIL"))
        if not ok:
            for e in expect:
                if e.encode() not in out:
                    print("      ✗ 期望出现却没出现: %r" % e)
            for f in forbid:
                if f.encode() in out:
                    print("      ✗ 不该出现却出现了: %r" % f)
            print("      原始输出尾部: %r" % (out if verbose else out[-400:]))
        return ok
    finally:
        # 先 C-u 杀掉整行 —— 绝不能让半截命令行被回车执行
        try:
            os.write(fd, b"\x15q\n")
            drain(fd, 0.4)
        except OSError:
            pass
        try:
            os.close(fd)
        except OSError:
            pass
        reap(pid)


def main():
    ap = argparse.ArgumentParser(description="dbg REPL 的 UI 行为测试（pty 驱动，不需要板子）")
    ap.add_argument("-v", "--verbose", action="store_true", help="失败时打印完整原始输出")
    args = ap.parse_args()

    if not os.path.exists(TOOL):
        sys.exit("找不到被测程序 %s" % TOOL)
    if not glob.glob("/usr/bin/script") and os.name != "posix":
        sys.exit("本测试需要 POSIX pty")

    print("被测: %s（--no-connect，不需要板子）" % os.path.relpath(TOOL, HERE))
    print()
    global TMP_HOME
    TMP_HOME = tempfile.mkdtemp(prefix="dbg_ui_test_home_")
    make_probes()
    bad = 0
    try:
        # ---- 命令名补全 --------------------------------------------------
        bad += not case("命令名: he<Tab>", ["he\t"], ["(dbg) help"], verbose=args.verbose)

        # ---- 路径补全：单匹配 --------------------------------------------
        # 探针文件只在 build/ 下，所以补出来就证明真的按 build/ 去找了
        bad += not case("单匹配: l build/zz_tab_probe<Tab>",
                        ["l build/zz_tab_probe\t"],
                        ["l build/zz_tab_probe.hex"], verbose=args.verbose)

        # ---- 路径补全：插入必须保留完整路径 ------------------------------
        # 这条是"不能图省事只返回 basename"的保险：只返回文件名的话，
        # 候选列表看着对，但插进去变成 `l bad.s`，命令就错了。
        bad += not case("插入保留完整路径: l build/zzprobe_dir/ba<Tab>",
                        ["l build/zzprobe_dir/ba\t"],
                        ["l build/zzprobe_dir/bad.s"], verbose=args.verbose)

        # ---- 列表不带目录前缀（对齐 bash / gdb）--------------------------
        bad += not case("列表不带前缀: l build/zzprobe_dir/<Tab><Tab>",
                        ["l build/zzprobe_dir/\t\t"],
                        ["a.vvp", "b.vvp", "bad.s"],
                        forbid=["zzprobe_dir/a.vvp"], verbose=args.verbose)

        # ---- 列的是该目录的内容，不是当前目录的 --------------------------
        # 反向断言 dbg_host.py：它只在 tops/dbg/（当前目录）里，不在 build/ 里。
        # 少了这条，"退化成列当前目录"也能假装通过。
        bad += not case("列的是 build/ 而非当前目录: l build/<Tab><Tab>",
                        ["l build/\t\t"],
                        ["zz_tab_probe.hex"],
                        forbid=["dbg_host.py"], verbose=args.verbose)

        # ---- 目录补完自动带 '/' ------------------------------------------
        bad += not case("目录补完带 /: l b<Tab>", ["l b\t"], ["l build/"],
                        verbose=args.verbose)

        # ---- 第二级相对路径 ----------------------------------------------
        bad += not case("第二级路径: l prog/le<Tab>", ["l prog/le\t"],
                        ["l prog/led_flow.s"], verbose=args.verbose)

        # ---- 多个候选只补公共前缀，不许越界 -------------------------------
        bad += not case("多候选不越界: l dbg<Tab>", ["l dbg\t"], ["l dbg"],
                        forbid=["dbg_host.py"], verbose=args.verbose)
    finally:
        drop_probes()
        if TMP_HOME:
            shutil.rmtree(TMP_HOME, ignore_errors=True)

    print()
    if not bad:
        print("DBG-UI RESULT: PASS")
    else:
        print("DBG-UI RESULT: FAIL（%d 项没过）" % bad)
    return 1 if bad else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
