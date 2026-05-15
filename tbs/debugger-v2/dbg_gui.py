#!/usr/bin/env python3
"""MyRISC-32 Debugger GUI — FIFO 直连，零中间层"""
import tkinter as tk
from tkinter import scrolledtext
import subprocess, os, signal, threading, queue, re

FIFO = "/tmp/debugger.fifo"

class DebugGUI:
    def __init__(self, root):
        self.root = root
        self.root.title("🐚 MyRISC-32 Debugger")
        self.root.geometry("720x540")
        self.vvp = None
        self.out_q = queue.Queue()

        # --- 输出区 ---
        self.log_area = scrolledtext.ScrolledText(root, font=("Consolas", 10), height=25)
        self.log_area.pack(fill=tk.BOTH, expand=True)

        # --- 输入区 ---
        inp_frame = tk.Frame(root)
        inp_frame.pack(fill=tk.X)
        self.cmd = tk.Entry(inp_frame, font=("Consolas", 11))
        self.cmd.pack(side=tk.LEFT, fill=tk.X, expand=True, padx=2)
        self.cmd.bind("<Return>", self.send_cmd)
        tk.Button(inp_frame, text="Send", command=self.send_cmd).pack(side=tk.RIGHT)

        # --- 快捷按钮 ---
        btn_frame = tk.Frame(root)
        btn_frame.pack(fill=tk.X)
        for label, cmd in [("⏭ s", "s"), ("⏭ n", "n"), ("▶ r", "r"), ("🔃 rs", "rs"),
                           ("📋 d r", "d r"), ("💾 d m 0 8", "d m 0 8"),
                           ("🛑 q", "q")]:
            tk.Button(btn_frame, text=label, command=lambda c=cmd: self._send(c)
                     ).pack(side=tk.LEFT, padx=1)

        # 定时检查 VVP 输出
        self.root.after(100, self.poll_vvp)

    def start_vvp(self):
        """启动 VVP 并创建 FIFO"""
        try: os.remove(FIFO)
        except FileNotFoundError: pass
        os.mkfifo(FIFO)

        self.log("--- 启动 VVP ---\n")
        # 必须 cd 到项目目录
        project = os.path.expanduser("~/srcs/myrisc-32")
        self.vvp = subprocess.Popen(
            ["vvp", "/tmp/dbgr_v2.vvp"],
            cwd=project,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            universal_newlines=True, bufsize=1
        )

        # 线程：读 VVP stdout → 队列
        def reader():
            for line in self.vvp.stdout:
                self.out_q.put(line)
        threading.Thread(target=reader, daemon=True).start()

    def poll_vvp(self):
        """从队列取 VVP 输出刷到文本框"""
        while not self.out_q.empty():
            line = self.out_q.get_nowait()
            self.log(line)
        self.root.after(100, self.poll_vvp)

    def send_cmd(self, event=None):
        cmd = self.cmd.get().strip()
        if cmd:
            self.cmd.delete(0, tk.END)
            self._send(cmd)

    def _send(self, cmd):
        """写命令到 FIFO（在新线程，避免阻塞 GUI）"""
        self.log(f">> {cmd}\n")
        threading.Thread(target=self._write_fifo, args=(cmd,), daemon=True).start()

    def _write_fifo(self, cmd):
        with open(FIFO, "w") as f:
            f.write(cmd + "\n")

    def log(self, text):
        self.log_area.insert(tk.END, text)
        self.log_area.see(tk.END)

    def close(self):
        if self.vvp:
            self.vvp.terminate()
        try: os.remove(FIFO)
        except: pass

if __name__ == "__main__":
    root = tk.Tk()
    gui = DebugGUI(root)
    gui.start_vvp()
    root.protocol("WM_DELETE_WINDOW", gui.close)
    root.mainloop()
