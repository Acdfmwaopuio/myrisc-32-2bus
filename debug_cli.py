#!/usr/bin/env python3
"""
MyRISC-32 Remote Debug CLI — FIFO IPC

Usage: python3 debug_cli.py [command ...]

Protocol:
  - VVP testbench opens /tmp/dbg_cmd.fifo (blocks until writer connects)
  - Python opens /tmp/dbg_cmd.fifo with O_WRONLY (blocks until VVP is ready to read)
  - Commands are line-delimited strings written to the FIFO
  - Responses go to /tmp/dbg_rsp.txt
"""
import subprocess, os, time, sys

HERE = os.path.dirname(os.path.realpath(__file__))
VVP = "/tmp/cputb_remote"
FIFO = "/tmp/dbg_cmd.fifo"
RSP = "/tmp/dbg_rsp.txt"

def build():
    """Rebuild testbench."""
    srcs = [
        "instruction_decoder.v", "pcptr.v", "cpu_main.v", "instr_reg.v",
        "regf.v", "mcode_ctrl_v2.v", "soc.v", "north_bridge.v",
        "alu.v", "div32.v", "mul32.v", "handshake_bus_ram_64K.v",
        "virt_sram.v", "intr_ctrl.v",
        "devices/usart/usart-controller.v", "devices/usart/usart-tx.v",
        "devices/usart/usart-rx.v", "devices/virt-usart-term/virt-term.v",
        "tbs/cputb-remote.v",
    ]
    r = subprocess.run(
        ["iverilog", "-D", "test", "-g2012", "-s", "cputb_remote",
         "-o", VVP] + srcs,
        cwd=HERE, capture_output=True, text=True
    )
    if r.returncode != 0:
        print(f"Build failed:\n{r.stderr}", file=sys.stderr)
        sys.exit(1)

def read_rsp():
    """Read RSP file and delete it. Returns None if doesn't exist."""
    if not os.path.exists(RSP):
        return None
    with open(RSP) as f:
        content = f.read()
    os.unlink(RSP)
    return content

def wait_rsp(timeout=5):
    """Wait for RSP file. Returns content or None on timeout."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        rsp = read_rsp()
        if rsp:
            return rsp
        time.sleep(0.05)
    return None

def main():
    # Cleanup stale state
    subprocess.run(['pkill', '-9', '-x', 'vvp'], capture_output=True)
    for p in (FIFO, RSP):
        try: os.unlink(p)
        except: pass

    # Build
    build()
    print(f"Build: {VVP}", flush=True)

    # Create FIFO
    os.mkfifo(FIFO)
    print(f"FIFO: {FIFO}", flush=True)

    # Open FIFO O_RDWR BEFORE starting VVP
    # VVP opens FIFO O_RDONLY in initial block. If FIFO has a writer (us),
    # VVP's $fopen returns immediately and simulation proceeds.
    fifo_fd = os.open(FIFO, os.O_RDWR)
    print(f"FIFO writer opened", flush=True)

    # Start VVP (stdout to devnull for speed)
    proc = subprocess.Popen(
        [VVP],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        cwd=HERE,
    )
    print(f"VVP PID: {proc.pid}", flush=True)

    # Step 1: Wait for INIT RSP (includes initial state dump)
    rsp = wait_rsp(timeout=10)
    if rsp is None:
        print("TIMEOUT: no initial RSP", file=sys.stderr)
        proc.terminate()
        sys.exit(1)
    print("=== INIT RSP ===")
    for l in rsp.strip().split('\n'):
        if '=' in l and (l.startswith('pc=') or l.startswith('r') or l.startswith('cycles')):
            print(f"  {l}")
        elif l in ('.', ''):
            pass
        else:
            print(f"  {l}")

    # VVP opened FIFO in initial block and is now at ST_HALT waiting in $fgets.
    # We write commands to the FIFO.
    print("\nReady. Sending commands...", flush=True)

    # Step 3: Interactive command loop
    def send_cmd(cmd):
        """Send one command and print response. Returns False if should exit."""
        if cmd in ("quit", "exit"):
            os.write(fifo_fd, b"quit\n")
            print("quit")
            return False
        os.write(fifo_fd, (cmd + "\n").encode())
        rsp = wait_rsp(timeout=15)
        if rsp is None:
            print(f"  [TIMEOUT] no response for '{cmd}'")
            return False
        for l in rsp.strip().split('\n'):
            if '=' in l or 'halted' in l or 'state' in l:
                print(f"  {l}")
        return True

    if len(sys.argv) > 1:
        # Batch mode: comma-separated or space-separated arguments
        for arg in sys.argv[1:]:
            for cmd in arg.split(','):
                cmd = cmd.strip()
                if cmd:
                    print(f"> {cmd}", flush=True)
                    if not send_cmd(cmd):
                        break
    else:
        # Interactive mode
        print("\nMyRISC-32 Debug CLI. Type 'help' or '?' for commands, 'quit' to exit.")
        try:
            import readline
        except ImportError:
            pass
        while True:
            try:
                cmd = input("> ").strip()
            except (EOFError, KeyboardInterrupt):
                print()
                break
            if not cmd:
                continue
            if cmd in ("help", "?"):
                print("  halt       — 暂停, 显示状态")
                print("  regs       — 显示所有寄存器")
                print("  s [n]      — 执行 n 条指令后暂停 (默认1)")
                print("  step [n]   — 同上")
                print("  run [n]    — 连续运行 n 条指令")
                print("  go         — 连续运行")
                print("  cycle [n]  — 执行 n 个时钟周期")
                print("  mem addr   — 显示内存")
                print("  break addr — 设置断点")
                print("  reset      — 复位")
                print("  quit/exit  — 退出")
                continue
            if cmd == "quit" or cmd == "exit":
                if not send_cmd(cmd):
                    break
                break
            print(f"> {cmd}", flush=True)
            if not send_cmd(cmd):
                break

    # Cleanup
    os.close(fifo_fd)
    proc.terminate()
    proc.wait(2)
    for p in (FIFO, RSP):
        try: os.unlink(p)
        except: pass
    print("Done.")

if __name__ == "__main__":
    main()
