#!/usr/bin/env python3
"""
MyRISC-32 Remote Debug CLI

Usage:
  ./debug_cli.py            # Build + run
  ./debug_cli.py --no-build  # Run without rebuild
  ./debug_cli.py build       # Just build

Protocol:
  /tmp/dbg_cmd.txt  → CLI writes command here
  /tmp/dbg_rsp.txt  → Testbench writes response here

  Handshake:
    1. CLI deletes both files
    2. CLI writes command to cmd file, fsync
    3. CLI sends "continue\\n" to vvp's stdin
    4. Testbench reads cmd file, overwrites it with "OK\\n" (ACK)
    5. Testbench processes command, writes rsp file, calls $stop
    6. CLI waits for rsp file, reads it, deletes
"""

import cmd
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent

# IPC files in /tmp (avoid SSD wear, race-safe with tmpfs)
CMD_FILE = Path("/tmp/dbg_cmd.txt")
RSP_FILE = Path("/tmp/dbg_rsp.txt")


def _delete_both():
    for f in (CMD_FILE, RSP_FILE):
        try:
            f.unlink()
        except FileNotFoundError:
            pass


def _write_cmd(text: str):
    """Delete both, write cmd, fsync."""
    _delete_both()
    time.sleep(0.03)
    CMD_FILE.write_text(text.strip() + "\n")
    # ensure written to disk / tmpfs
    CMD_FILE.touch()


def _wait_rsp(timeout=5.0) -> list[str]:
    """Wait for RSP_FILE, read + delete, return lines."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if RSP_FILE.exists():
            text = RSP_FILE.read_text()
            RSP_FILE.unlink()
            return [l.strip() for l in text.strip().split("\n")]
        time.sleep(0.02)
    return ["[Timeout]"]


class MyRISC32DebugCLI(cmd.Cmd):
    intro = """
\u001b[96m\u2554\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2557
\u2551    MyRISC-32 Remote Debug CLI      \u2551
\u255a\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u2550\u255d\u001b[0m
Type 'help' for commands.
"""
    prompt = "\U0001f99e myrisc32> "

    def __init__(self, vvp_proc=None):
        super().__init__()
        self.vvp_proc = vvp_proc
        self.last_state = {}
        self._delete_on_quit = True

    # ─── IPC ────────────────────────────────────────────

    def _interact(self, cmd_text: str, timeout=5.0) -> list[str]:
        """Write cmd → continue vvp → wait for rsp."""
        _write_cmd(cmd_text)
        time.sleep(0.05)
        if self.vvp_proc:
            try:
                self.vvp_proc.stdin.write(b"continue\n")
                self.vvp_proc.stdin.flush()
            except BrokenPipeError:
                pass
        return _wait_rsp(timeout)

    # ─── State parsing ─────────────────────────────────

    def _parse_state(self, lines: list[str]) -> dict:
        state = {}
        mode = None
        regs = {}
        for line in lines:
            if line == "state:":
                mode = "state"
                continue
            elif line == "reg:":
                mode = "reg"
                continue
            elif line == ".":
                break
            if mode == "state":
                if line.startswith("pc="):
                    state["pc"] = line[3:]
                elif line.startswith("instr="):
                    state["instr"] = line[6:]
                elif line.startswith("cycles="):
                    state["cycles"] = int(line[7:])
                elif line.startswith("instrs="):
                    state["instrs"] = int(line[7:])
                elif line.startswith("r") and "=" in line:
                    parts = line.split("=", 1)
                    if parts[0].startswith("r"):
                        try:
                            rn = int(parts[0][1:])
                            regs[rn] = parts[1]
                        except ValueError:
                            pass
        if regs:
            state["regs"] = regs
        self.last_state = state
        return state

    def _show_state(self, state: dict | None = None):
        if state is None:
            state = self.last_state
        if not state:
            return
        pc = state.get("pc", "?")
        instr = state.get("instr", "?")
        cycles = state.get("cycles", "?")
        instrs = state.get("instrs", "?")
        regs = state.get("regs", {})

        print(f"  PC={pc}  instr={instr}")
        print(f"  cycles={cycles}  instrs_retired={instrs}")

        abi_map = ["zero", "ra", "sp", "gp", "tp",
                   "a0", "a1", "a2", "a3",
                   "s0", "s1", "s2",
                   "t0", "t1", "t2", "tp2"]
        for rn in sorted(regs):
            if rn == 0:
                continue
            name = abi_map[rn] if rn < len(abi_map) else f"r{rn}"
            val = regs[rn]
            print(f"  {name:5s}(r{rn}) = 0x{val}")

    # ─── Commands ──────────────────────────────────────

    def do_step(self, arg):
        """step [n] — Execute N instructions then halt."""
        n = arg.strip() or "1"
        lines = self._interact(f"step {n}")
        state = self._parse_state(lines)
        print(f"Stepped {n} instruction(s)")
        self._show_state(state)

    def do_run(self, _arg):
        """run — Execute freely (until breakpoint or Ctrl+C)."""
        lines = self._interact("run")
        state = self._parse_state(lines)
        if "pc" in state:
            self._show_state(state)

    do_go = do_run

    def do_regs(self, _arg):
        """regs — Dump all registers."""
        self._show_state(self._parse_state(self._interact("regs")))

    def do_reg(self, arg):
        """reg <n> — Dump single register."""
        if not arg.strip():
            return self.do_regs("")
        try:
            rn = int(arg.strip())
        except ValueError:
            print(f"Bad register: {arg}")
            return
        for line in self._interact(f"reg {rn}"):
            if line not in ("reg", ".", ""):
                print(f"  {line}")

    def do_pc(self, _arg):
        """pc — Show program counter."""
        for line in self._interact("pc"):
            print(f"  {line}")

    def do_mem(self, arg):
        """mem <hex_addr> [count] — Dump memory words."""
        parts = arg.strip().split()
        if not parts:
            print("Usage: mem <hex_addr> [count]")
            return
        addr = parts[0]
        cnt = parts[1] if len(parts) > 1 else "1"
        for line in self._interact(f"mem {addr} {cnt}"):
            if line not in ("mem", ".", ""):
                print(f"  {line}")

    def do_break(self, arg):
        """break <addr> | break list | break del <n>"""
        if not arg.strip():
            print("Usage: break <addr> | break list | break del <n>")
            return
        for line in self._interact(f"break {arg.strip()}"):
            if line and line != ".":
                print(f"  {line}")

    def do_halt(self, _arg):
        """halt — Stop execution."""
        self._interact("halt")

    def do_cycles(self, _arg):
        """cycles — Show cycle/instr count."""
        for line in self._interact("cycles"):
            if line:
                print(f"  {line}")

    def do_reset(self, _arg):
        """reset — Reset CPU."""
        lines = self._interact("reset")
        self._show_state(self._parse_state(lines))
        print("CPU reset")

    def do_quit(self, _arg):
        """quit — Exit debugger."""
        if self.vvp_proc:
            try:
                _write_cmd("quit")
                self.vvp_proc.stdin.write(b"continue\n")
                self.vvp_proc.stdin.flush()
            except Exception:
                pass
            try:
                self.vvp_proc.terminate()
                self.vvp_proc.wait(timeout=2)
            except Exception:
                self.vvp_proc.kill()
        _delete_both()
        print("Bye!")
        return True

    do_exit = do_quit

    def do_help(self, _arg):
        """Show help."""
        print()
        print("  step [n]     Step N instructions")
        print("  run|go       Run until breakpoint")
        print("  regs|reg [n] Dump registers")
        print("  pc           Show program counter")
        print("  mem <a> [n]  Dump N words from addr")
        print("  break <a>    Set / list / del breakpoint")
        print("  halt         Stop execution")
        print("  reset        Reset CPU")
        print("  cycles       Show counts")
        print("  quit|exit    Exit")
        print()
        self._interact("help")

    def default(self, line):
        if line.strip():
            print(f"Unknown: {line}. Type 'help'.")


# ─── Build ────────────────────────────────────────────

def build():
    print("Building cputb-remote...")
    srcs = [
        "instruction_decoder.v", "pcptr.v", "cpu_main.v", "instr_reg.v",
        "regf.v", "mcode_ctrl_v2.v", "soc.v", "north_bridge.v",
        "alu.v", "div32.v", "mul32.v",
        "handshake_bus_ram_64K.v", "virt_sram.v", "intr_ctrl.v",
        "devices/usart/usart-controller.v",
        "devices/usart/usart-tx.v",
        "devices/usart/usart-rx.v",
        "devices/virt-usart-term/virt-term.v",
        "tbs/cputb-remote.v",
    ]
    cmd = ["iverilog", "-D", "test", "-g2012",
           "-s", "cputb_remote", "-o", "/tmp/cputb_remote"] + srcs
    print("  " + " ".join(cmd))
    r = subprocess.run(cmd, capture_output=True, text=True, cwd=HERE)
    if r.returncode:
        print("BUILD FAILED:")
        print(r.stdout or r.stderr)
        sys.exit(1)
    print("  OK -> /tmp/cputb_remote")


# ─── Main ─────────────────────────────────────────────

def main():
    import argparse
    ap = argparse.ArgumentParser(description="MyRISC-32 Debug CLI")
    ap.add_argument("action", nargs="?", default="run", choices=["run", "build"])
    ap.add_argument("--no-build", action="store_true")
    args = ap.parse_args()

    if args.action == "build":
        return build()

    if not args.no_build:
        build()

    _delete_both()
    time.sleep(0.1)

    # Start vvp
    print("Starting simulation...")
    proc = subprocess.Popen(
        ["/tmp/cputb_remote"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        bufsize=1,
        cwd=HERE,
    )

    # Wait for initial halt (scan vvp output for "Halted")
    ready = False
    for line in proc.stdout:
        line = line.rstrip()
        print(f"  [vvp] {line}")
        if "Halted" in line and "time=" in line:
            break
        if "Ready" in line:
            ready = True
        if "Wait" in line:
            ready = True

    if not ready:
        print("ERROR: simulation didn't start properly")
        proc.terminate()
        sys.exit(1)

    # Read initial state from RSP_FILE
    time.sleep(0.1)
    state_lines = []
    if RSP_FILE.exists():
        state_lines = [l.strip() for l in RSP_FILE.read_text().strip().split("\n")]
        RSP_FILE.unlink()

    # Launch CLI
    cli = MyRISC32DebugCLI(vvp_proc=proc)
    cli._parse_state(state_lines)
    print(cli.intro)
    if cli.last_state:
        cli._show_state(cli.last_state)

    # Handle Ctrl+C gracefully
    def sighandler(sig, frame):
        print()
        cli.do_quit("")
    signal.signal(signal.SIGINT, sighandler)

    try:
        cli.cmdloop()
    except KeyboardInterrupt:
        cli.do_quit("")
    except BrokenPipeError:
        print("\n[vvp] Simulation ended.")


if __name__ == "__main__":
    main()
