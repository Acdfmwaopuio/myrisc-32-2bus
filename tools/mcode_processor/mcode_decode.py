#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
mcode_decode.py — MyRISC-32 微程序控制字解码器（debug 工具）

把 32bit 控制字翻译成"信号字段 + 宏表达式"，省得每次手算 bit。

数据来源（全部读仓库里的现有文件，避免和 RTL 脱节）:
  * 位布局      : tools/mcode_processor/rules/signal_pos_map.txt
                  （与 RTL 的 mctrl_signal_bitmap_v2.vh 一一对应）
  * 符号名/编码 : tools/mcode_processor/rules/mux_macros.h
                  （abus_sel_* / bbus_sel_* / alu_op_* / mc_wait_* / pc_branch_* ...）
  * 编译后微码  : data/mcode_init.hex（由 mcode_packer.py 生成）
  * opcode 入口 : data/oem.hex
  * 微码源码    : tools/mcode_processor/mcode_srcs/（--src 时显示对应源码行）

用法示例:
  # 解单独一个控制字
  python3 tools/mcode_processor/mcode_decode.py -w 0x04800168
  python3 tools/mcode_processor/mcode_decode.py -w 0x0C000004

  # 解某个微码地址 / 某条指令的整段微程序（-s 显示源码行）
  python3 tools/mcode_processor/mcode_decode.py -a 0x004
  python3 tools/mcode_processor/mcode_decode.py -o 0x1 --src

  # 列出全部 opcode / 解码全部微码
  python3 tools/mcode_processor/mcode_decode.py --list
  python3 tools/mcode_processor/mcode_decode.py --all

  # 反查：哪些微码字置了某信号
  python3 tools/mcode_processor/mcode_decode.py --find rf_we
  python3 tools/mcode_processor/mcode_decode.py --find alu_op_add
  python3 tools/mcode_processor/mcode_decode.py --find "alu_operate=1"

  # 只看符号表达式（脚本里好 grep）
  python3 tools/mcode_processor/mcode_decode.py --all --short
"""

import argparse
import os
import re
import sys

# 被 head/grep 截断时安静退出，不报 BrokenPipeError
try:
    import signal
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)
except (ImportError, AttributeError, ValueError):
    pass

# ---------------------------------------------------------------------------
# 路径
# ---------------------------------------------------------------------------
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
ROOT       = os.path.normpath(os.path.join(SCRIPT_DIR, "..", ".."))
DEF_MCODE  = os.path.join(ROOT, "data", "mcode_init.hex")
DEF_OEM    = os.path.join(ROOT, "data", "oem.hex")
DEF_MAP    = os.path.join(SCRIPT_DIR, "rules", "signal_pos_map.txt")
SRC_DIR    = os.path.join(SCRIPT_DIR, "mcode_srcs")

# ---------------------------------------------------------------------------
# 字段定义: (显示名, signal_pos_map 里的前缀, 说明)
# 顺序即打印顺序
# ---------------------------------------------------------------------------
FIELDS = [
    ("abus_sel",       "abus_sel",       "A 总线选择"),
    ("bbus_sel",       "bbus_sel",       "B 总线选择"),
    ("alu_operate",    "au.operate",     "ALU 操作码"),
    ("pc_fw_en",       "pc_fw_en",       "PC 前推使能"),
    ("pc_branch_en",   "pc_branch_en",   "分支使能"),
    ("pc_branch_type", "pc_branch_type", "分支类型"),
    ("req_valid",      "req_valid",      "总线请求有效"),
    ("req_we",         "req_we",         "总线写使能(1=写 0=读)"),
    ("req_byte_en",    "req_byte_en",    "字节使能"),
    ("rf_we",          "rf_we",          "寄存器堆写使能"),
    ("imm_use_field",  "imm_use_field",  "立即数来源"),
    ("ir_we",          "ir_we",          "指令寄存器写使能"),
    ("mctl_nrst",      "mctl_nrst",      "微码控制器 nrst"),
    ("mc_wait_signum", "mc_wait_signum", "等待信号选择"),
    ("dtmp_we",        "dtmp_we",        "暂存寄存器写使能"),
    ("dtmp_idx",       "dtmp_idx",       "暂存寄存器选择"),
]

# ---------------------------------------------------------------------------
# 取值 -> 符号名 (来自 mux_macros.h)
#   总线选择 / ALU / 分支: (宏后缀, 说明)，最终宏名 = 前缀 + 后缀
# ---------------------------------------------------------------------------
BUS_SRC = {
    0:  ("0",        "常量 0"),
    1:  ("req_rdata", "总线读回数据"),
    2:  ("iret_addr", "中断返回地址"),
    3:  ("isr_entry", "中断入口地址"),
    4:  ("pc",        "PC (pc.pointing)"),
    5:  ("4",         "常量 4"),
    6:  ("simm32",    "符号扩展立即数 id.simm32"),
    7:  ("uimm32",    "零扩展立即数 id.uimm32"),
    8:  ("rd1",       "寄存器堆 rd1"),
    9:  ("rd2",       "寄存器堆 rd2"),
    10: ("alu_res",   "ALU 结果 au.result"),
    11: ("dtmp0",     "暂存寄存器 data_temp[0]"),
    12: ("dtmp1",     "暂存寄存器 data_temp[1]"),
    # ⚠ 13 原来漏了（表到 12 就断了）。它一直在用：2F-jal 的 step1
    #   （`abus_sel_past_pc` & `bbus_sel_simm32`）就是 bus 13，
    #   解码时一直显示成 `abus_sel_? 未定义`。09-auipc 也用同一个口。
    #   宏见 rules/mux_macros.h 的 abus_sel_past_pc（= abus_sel[3]&[2]&[0]）。
    13: ("past_pc",   "本条指令地址 CUR_PC (past_pc)"),
}

ALU_OP = {
    0:  ("nop",   "NOP 直通 p1"),
    1:  ("add",   "ADD p1 + p2"),
    2:  ("sub",   "SUB p1 - p2"),
    3:  ("and",   "AND p1 & p2"),
    4:  ("or",    "OR  p1 | p2"),
    5:  ("xor",   "XOR p1 ^ p2"),
    6:  ("nor",   "NOR ~(p1|p2)"),
    7:  ("gshl",  "GSHL 统一移位(bit5 决定左右)"),
    8:  ("grol",  "GROL 统一循环移位(bit5 决定方向)"),
    9:  ("cmp",   "CMP 有符号比较"),
    10: ("cmpu",  "CMPU 无符号比较"),
    12: ("mulul", "MULL 乘法低 32 位"),
    13: ("muluh", "MULH 乘法高 32 位"),
    14: ("divu",  "DIVU 除法"),
    15: ("remu",  "REMU 取余"),
}

# pc_branch_type -> branch_signs[type]，见 cpu_2bus_ver.v
BRANCH = {
    0: ("j",    "J   无条件"),
    1: ("beq",  "BEQ p1 == p2"),
    2: ("bne",  "BNE p1 != p2"),
    3: ("bgt",  "BGT p1 >  p2"),
    4: ("blt",  "BLT p1 <  p2"),
    5: ("bz",   "BZ  result == 0"),
    6: ("bgez", "BGEZ p1 >= p2"),
    7: ("blez", "BLEZ p1 <= p2"),
}
BRANCH_ALIAS = {6: ["pc_branch_bge"], 7: ["pc_branch_ble"]}

# mc_wait_signum -> mcode_ctrl_v2.v 的 wtype_*
WAIT = {
    0: ("none",      "不等待，直接 step++"),
    1: ("req_ready", "等 req_ready"),
    2: ("req_done",  "等 req_done"),
    3: ("alu_done",  "等 alu_done"),
    7: ("stop",      "主动卡死"),
}

# req_byte_en 常见取值
BYEN = {
    0x0: ("none",  "无字节"),
    0x1: ("byte",  "1 字节"),
    0x3: ("word",  "2 字节"),
    0xF: ("dword", "4 字节"),
}


def byen_name(v):
    if v in BYEN:
        return BYEN[v]
    # 非标准组合，退回按位描述
    return ("bits%x" % v, "非标准组合 0b%04b" % v)


# ---------------------------------------------------------------------------
# 解析 signal_pos_map.txt
# ---------------------------------------------------------------------------
def load_positions(path):
    """返回 {信号名: bit}，例如 {'abus_sel[0]':0, 'pc_fw_en':12}"""
    pos = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.split("//")[0].strip()
            m = re.match(r'"([^"]+)"\s+(\d+)', line)
            if m:
                pos[m.group(1)] = int(m.group(2))
    if not pos:
        sys.exit("错误: %s 里没解析出任何位定义" % path)
    return pos


def field_layout(pos, base):
    """
    返回 (lo, hi, {n: bit})，n 是 [n] 里的下标。
    标量信号（无 [n]）返回 (0, 0, {0: bit})。
    """
    if base in pos:
        return 0, 0, {0: pos[base]}
    idx = {}
    pat = re.compile(re.escape(base) + r"\[(\d+)\]")
    for name, bit in pos.items():
        m = pat.fullmatch(name)
        if m:
            idx[int(m.group(1))] = bit
    if not idx:
        raise KeyError("signal_pos_map.txt 里找不到 %s" % base)
    return min(idx), max(idx), idx


def build_layout(pos):
    """字段名 -> (lo, hi, {下标: bit})"""
    return {name: field_layout(pos, base) for name, base, _ in FIELDS}


def decode(w, layout):
    """控制字 -> {字段名: 数值}"""
    out = {}
    for name, _, _ in FIELDS:
        lo, hi, bits = layout[name]
        v = 0
        for i in range(lo, hi + 1):
            if (w >> bits[i]) & 1:
                v |= 1 << (i - lo)
        out[name] = v
    return out


# ---------------------------------------------------------------------------
# 符号表达式 / 符号集合
# ---------------------------------------------------------------------------
def active_symbols(d, w):
    """该控制字"置起来"的符号名集合（供 --find 反查）"""
    syms = set()

    if d["mctl_nrst"]:
        syms.add("mctl_nrst")
        syms.add("mc_op_sel_id")
    else:
        syms.add("mc_op_sel_rst")

    if d["abus_sel"] in BUS_SRC and d["abus_sel"] != 0:
        syms.add("abus_sel_" + BUS_SRC[d["abus_sel"]][0])
    if d["bbus_sel"] in BUS_SRC and d["bbus_sel"] != 0:
        syms.add("bbus_sel_" + BUS_SRC[d["bbus_sel"]][0])

    syms.add("alu_op_" + ALU_OP.get(d["alu_operate"], ("unk",))[0])

    if d["pc_fw_en"]:
        syms.add("pc_fw_en")
    if d["pc_branch_en"]:
        syms.add("pc_branch_en")
        bn = BRANCH.get(d["pc_branch_type"], ("unk",))[0]
        syms.add("pc_branch_" + bn)
        for a in BRANCH_ALIAS.get(d["pc_branch_type"], []):
            syms.add(a)

    if d["imm_use_field"]:
        syms.add("imm_use_rdr")
    else:
        syms.add("imm_use_rs2")

    syms.add("mc_wait_" + WAIT.get(d["mc_wait_signum"], ("unk",))[0])

    if d["req_valid"]:
        syms.add("req_valid")
        syms.add("mem_store" if d["req_we"] else "mem_load")
        syms.add("req_byen_" + byen_name(d["req_byte_en"])[0])

    if d["rf_we"]:
        syms.add("rf_we")
    if d["ir_we"]:
        syms.add("ir_we")
    if d["dtmp_we"]:
        syms.add("dtmp_we")
    if d["dtmp_idx"]:
        syms.add("dtmp_idx")

    return syms


def sym_expr(d):
    """渲染成宏表达式风格，例如 mctl_nrst & abus_sel_rd1 & ... & mc_wait_none"""
    toks = []

    toks.append("mctl_nrst" if d["mctl_nrst"] else "~mctl_nrst")

    if d["abus_sel"] in BUS_SRC and d["abus_sel"] != 0:
        toks.append("abus_sel_" + BUS_SRC[d["abus_sel"]][0])
    if d["bbus_sel"] in BUS_SRC and d["bbus_sel"] != 0:
        toks.append("bbus_sel_" + BUS_SRC[d["bbus_sel"]][0])

    toks.append("alu_op_" + ALU_OP.get(d["alu_operate"], ("unk",))[0])

    if d["pc_fw_en"]:
        toks.append("pc_fw_en")
    if d["pc_branch_en"]:
        toks.append("pc_branch_en")
        toks.append("pc_branch_" + BRANCH.get(d["pc_branch_type"], ("unk",))[0])

    if d["req_valid"]:
        toks.append("req_valid")
        toks.append("mem_store" if d["req_we"] else "mem_load")
        toks.append("req_byen_" + byen_name(d["req_byte_en"])[0])

    if d["rf_we"]:
        toks.append("rf_we")
    if d["ir_we"]:
        toks.append("ir_we")
    if d["dtmp_we"]:
        toks.append("dtmp_we")

    toks.append("imm_use_rdr" if d["imm_use_field"] else "imm_use_rs2")
    toks.append("mc_wait_" + WAIT.get(d["mc_wait_signum"], ("unk",))[0])
    return " & ".join(toks)


# ---------------------------------------------------------------------------
# 解析微码文件
# ---------------------------------------------------------------------------
def parse_mcode(path):
    """
    返回 [{opcode, name, addr, words:[int,...]}, ...]
    识别 mcode_packer.py 生成的注释: // <name> (0x<op>), N words  后跟 @ADDR
    """
    groups = []
    cur = None
    with open(path, encoding="utf-8") as f:
        for raw in f:
            line = raw.strip()
            if not line:
                continue
            if line.startswith("//"):
                m = re.match(r"//\s*(.+?)\s*\(0x([0-9A-Fa-f]+)\)\s*,\s*(\d+)\s+words?",
                             line)
                if m:
                    cur = {"name": m.group(1), "opcode": int(m.group(2), 16),
                           "addr": None, "words": []}
                    groups.append(cur)
                continue
            if line.startswith("@"):
                if cur is not None:
                    cur["addr"] = int(line[1:], 16)
                continue
            tok = line.split("//")[0].strip()
            if re.fullmatch(r"[0-9A-Fa-f]{8}", tok) and cur is not None:
                cur["words"].append(int(tok, 16))
    groups = [g for g in groups if g["addr"] is not None and g["words"]]
    groups.sort(key=lambda g: g["addr"])
    return groups


def parse_oem(path):
    """返回 {opcode: addr}"""
    oem = {}
    cur = None
    if not os.path.exists(path):
        return oem
    with open(path, encoding="utf-8") as f:
        for raw in f:
            line = raw.split("//")[0].strip()
            if not line:
                continue
            if line.startswith("@"):
                cur = int(line[1:], 16)
            elif cur is not None and re.fullmatch(r"[0-9A-Fa-f]{3}", line):
                oem[cur] = int(line, 16)
                cur = None
    return oem


def load_src_lines():
    """
    返回 {(opcode, name): [源码行, ...]}
    源文件名形如 01-addi → opcode=0x01, name='addi'
    """
    table = {}
    if not os.path.isdir(SRC_DIR):
        return table
    for fn in sorted(os.listdir(SRC_DIR)):
        p = os.path.join(SRC_DIR, fn)
        if not os.path.isfile(p):
            continue
        m = re.match(r"^([0-9A-Fa-f]+)-(.+)$", fn)
        if not m:
            continue
        try:
            with open(p, encoding="utf-8") as f:
                lines = [l.rstrip("\n") for l in f]
        except OSError:
            continue
        table[(int(m.group(1), 16), m.group(2))] = lines
    return table


def find_group(groups, addr):
    for g in groups:
        if g["addr"] <= addr < g["addr"] + len(g["words"]):
            return g, addr - g["addr"]
    return None, None


# ---------------------------------------------------------------------------
# 输出
# ---------------------------------------------------------------------------
class C:
    on = sys.stdout.isatty()
    @classmethod
    def w(cls, s, code):
        return "\033[%sm%s\033[0m" % (code, s) if cls.on else s
    @classmethod
    def hi(cls, s):   return cls.w(s, "1;36")
    @classmethod
    def dim(cls, s):  return cls.w(s, "2")
    @classmethod
    def key(cls, s):  return cls.w(s, "1;33")


def bin32(w):
    b = format(w, "032b")
    return "_".join(b[i:i+4] for i in range(0, 32, 4))


def print_word_verbose(w, layout, title=None):
    d = decode(w, layout)
    if title:
        print(C.hi(title))
    print("  word = %s" % C.key("0x%08X" % w))
    print("  bin  = %s" % bin32(w))
    setbits = [i for i in range(32) if (w >> i) & 1]
    print("  置位 = %s" % (", ".join("bit%d" % i for i in setbits) or "(无)"))
    print("  " + "-" * 66)
    for name, _, desc in FIELDS:
        lo, hi, bitmap = layout[name]
        v = d[name]
        gmin, gmax = min(bitmap.values()), max(bitmap.values())
        bits = "[%d]" % gmin if gmin == gmax else "[%d:%d]" % (gmax, gmin)
        width = hi - lo + 1
        mark = C.key(" *") if v else "  "
        if name == "abus_sel" or name == "bbus_sel":
            pre = "abus_sel_" if name == "abus_sel" else "bbus_sel_"
            sym, note = BUS_SRC.get(v, ("?", "未定义"))
            extra = "%s%s" % (pre, sym) if v else "(未选)"
        elif name == "alu_operate":
            sym, note = ALU_OP.get(v, ("?", "未定义"))
            extra = "alu_op_" + sym
        elif name == "pc_branch_type":
            sym, note = BRANCH.get(v, ("?", "未定义"))
            extra = "pc_branch_" + sym
        elif name == "mc_wait_signum":
            sym, note = WAIT.get(v, ("?", "未定义"))
            extra = "mc_wait_" + sym
        elif name == "req_byte_en":
            sym, note = byen_name(v)
            extra = "req_byen_" + sym
        elif name == "imm_use_field":
            note = "rdr 复用为 imm16 高 4 位" if v else "rs2 复用为 imm16 高 4 位"
            extra = "imm_use_rdr" if v else "imm_use_rs2"
        elif name == "mctl_nrst":
            note = "控制器不复位(正常运行)" if v else "控制器复位"
            extra = "mctl_nrst" if v else "~mctl_nrst"
        elif name == "req_we":
            note = "写(store)" if v else "读(load)"
            extra = "mem_store" if v else "mem_load"
        else:
            note = desc
            extra = ""
        line = "  %s %-15s %-9s = %-3d %s" % (mark, name, bits, v,
                                              format(v, "0%db" % width))
        if extra:
            line += "  %-20s" % extra
        line += " %s" % C.dim(note)
        print(line)
    print("  " + "-" * 66)
    print("  符号式: %s" % C.hi(sym_expr(d)))


def print_word_short(w, layout, prefix=""):
    print("%s0x%08X  %s" % (prefix, w, sym_expr(decode(w, layout))))


def do_word(args, layout):
    for s in args.word:
        w = int(s, 0)
        if args.short:
            print_word_short(w, layout)
        else:
            print_word_verbose(w, layout)
            print()


def do_addr(args, layout, groups, oem):
    for s in args.addr:
        a = int(s, 0)
        g, step = find_group(groups, a)
        if g is None:
            print(C.hi("@%03X  (不在 mcode_init.hex 的已实现区间)" % a))
            continue
        title = "@%03X  %s (opcode 0x%02X) step %d/%d" % (
            a, g["name"], g["opcode"], step, len(g["words"]))
        w = g["words"][step]
        if args.short:
            print_word_short(w, layout, "@%03X  " % a)
        else:
            print_word_verbose(w, layout, title)
            if args.src:
                print_src(g, step)
            print()


def print_src(group, step):
    tbl = load_src_lines()
    lines = tbl.get((group["opcode"], group["name"]))
    if lines is None:
        return
    body = [l for l in lines if l.strip() and not l.strip().startswith("//")
            and not l.strip().startswith("#")]
    if step < len(body):
        print("  源码: %s" % C.dim(body[step].strip()))


def do_opcode(args, layout, groups, oem):
    by_op = {g["opcode"]: g for g in groups}
    for s in args.opcode:
        op = int(s, 0)
        g = by_op.get(op)
        if g is None:
            a = oem.get(op)
            if a is not None:
                print(C.hi("opcode 0x%02X 未实现（oem 指向 0x%03X，回落到 IF）" % (op, a)))
            else:
                print(C.hi("opcode 0x%02X 不存在于 oem.hex" % op))
            continue
        if args.short:
            print("%s (0x%02X) @%03X, %d words" % (g["name"], op, g["addr"],
                                                   len(g["words"])))
            for i, w in enumerate(g["words"]):
                print_word_short(w, layout, "  +%d " % i)
        else:
            print(C.hi("=== %s (0x%02X)  @%03X, %d words ===" %
                       (g["name"], op, g["addr"], len(g["words"]))))
            for i, w in enumerate(g["words"]):
                print_word_verbose(w, layout, "  step %d  @%03X" % (i, g["addr"] + i))
                if args.src:
                    print_src(g, i)
                print()


def do_all(args, layout, groups):
    for g in groups:
        if args.short:
            print("%s (0x%02X) @%03X, %d words" %
                  (g["name"], g["opcode"], g["addr"], len(g["words"])))
            for i, w in enumerate(g["words"]):
                print_word_short(w, layout, "  +%d " % i)
        else:
            print(C.hi("=== %s (0x%02X)  @%03X, %d words ===" %
                       (g["name"], g["opcode"], g["addr"], len(g["words"]))))
            for i, w in enumerate(g["words"]):
                print("  +%d @%03X  0x%08X  %s" %
                      (i, g["addr"] + i, w, sym_expr(decode(w, layout))))
                if args.src:
                    print_src(g, i)
            print()


def do_list(groups, oem):
    print("%-6s %-6s %-8s %s" % ("opcode", "addr", "words", "name"))
    print("-" * 60)
    for g in groups:
        print("0x%02X   @%03X   %-8d %s" %
              (g["opcode"], g["addr"], len(g["words"]), g["name"]))
    print("-" * 60)
    print("已实现 %d 条 opcode，共 %d 个微码字" %
          (len(groups), sum(len(g["words"]) for g in groups)))
    unimpl = sorted(set(range(256)) - {g["opcode"] for g in groups})
    print("未实现 opcode: %d 个（oem 指向 0x000 → 走 IF 公操作）" % len(unimpl))


def do_find(args, layout, groups):
    expr = args.find
    m = re.fullmatch(r"(\w+)\s*=\s*(\w+)", expr)
    if m:
        fname, fval = m.group(1), int(m.group(2), 0)
        if fname in layout:
            def pred(d, w, syms):
                return d[fname] == fval
            desc = "%s == %d" % (fname, fval)
        else:
            sys.exit("未知字段: %s（可用: %s）" %
                     (fname, ", ".join(n for n, _, _ in FIELDS)))
    else:
        def pred(d, w, syms):
            return expr in syms
        desc = "符号 %s" % expr

    hits = 0
    print(C.hi("=== 匹配 %s 的微码字 ===" % desc))
    for g in groups:
        for i, w in enumerate(g["words"]):
            d = decode(w, layout)
            syms = active_symbols(d, w)
            if pred(d, w, syms):
                hits += 1
                print("  %-14s (0x%02X) @%03X step %d  0x%08X  %s" %
                      (g["name"], g["opcode"], g["addr"] + i, i, w,
                       sym_expr(d)))
    print("共 %d 处" % hits)


# ---------------------------------------------------------------------------
def main():
    ap = argparse.ArgumentParser(
        description="MyRISC-32 微程序控制字解码器",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__)
    ap.add_argument("-w", "--word",   action="append", default=[],
                    help="要解码的控制字，如 0x04800168（可多次/逗号分隔）")
    ap.add_argument("-a", "--addr",   action="append", default=[],
                    help="要解码的微码地址，如 0x004（可多次）")
    ap.add_argument("-o", "--opcode", action="append", default=[],
                    help="要解码的 opcode，如 0x1（可多次）")
    ap.add_argument("--all",   action="store_true", help="解码全部微码")
    ap.add_argument("--list",  action="store_true", help="只列出 opcode 表")
    ap.add_argument("--find",  metavar="SYM|FIELD=VAL",
                    help="反查置了某符号/字段值的微码字，如 rf_we、alu_op_add、alu_operate=1")
    ap.add_argument("--src",   action="store_true", help="显示 mcode_srcs 里对应的源码行")
    ap.add_argument("--short", action="store_true", help="只输出符号表达式")
    ap.add_argument("--mcode", default=DEF_MCODE, help="mcode_init.hex 路径")
    ap.add_argument("--oem",   default=DEF_OEM,   help="oem.hex 路径")
    ap.add_argument("--map",   default=DEF_MAP,   help="signal_pos_map.txt 路径")
    ap.add_argument("--no-color", action="store_true", help="关闭颜色")
    args = ap.parse_args()

    if args.no_color:
        C.on = False

    # 支持 "0x1,0x2" 这种写法
    for attr in ("word", "addr", "opcode"):
        vals = []
        for v in getattr(args, attr):
            vals.extend(x for x in re.split(r"[,\s]+", v) if x)
        setattr(args, attr, vals)

    pos = load_positions(args.map)
    layout = build_layout(pos)
    groups = parse_mcode(args.mcode) if os.path.exists(args.mcode) else []
    oem = parse_oem(args.oem)

    if not (args.word or args.addr or args.opcode or args.all or args.list or args.find):
        ap.print_help()
        return 1

    if args.word:
        do_word(args, layout)
    if args.addr:
        do_addr(args, layout, groups, oem)
    if args.opcode:
        do_opcode(args, layout, groups, oem)
    if args.all:
        do_all(args, layout, groups)
    if args.list:
        do_list(groups, oem)
    if args.find:
        do_find(args, layout, groups)
    return 0


if __name__ == "__main__":
    sys.exit(main())
