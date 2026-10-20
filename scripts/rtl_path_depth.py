#!/usr/bin/env python3
# rtl_path_depth.py —— **不综合**地找出 RTL 里最长的组合路径
#
# 用法（一条命令；本脚本自己完成全部展开，可在仓库任意目录执行）
# ----
#   python3 scripts/rtl_path_depth.py                     # = make full 的配置，top10
#   python3 scripts/rtl_path_depth.py --topN 10 --brief   # 一行一条，只想要长度
#   python3 scripts/rtl_path_depth.py --topN 20 --full    # 带完整算子链
#   python3 scripts/rtl_path_depth.py --build full bus_pipe_flag=
#                                                         # 换配置：源清单照样自动取
#   python3 scripts/rtl_path_depth.py --from 'dm\.con_ready' --to 'dm\.(s_cur|tx_data)'
#                                                         # 量"某个源头自己的锥有多深"
#   python3 scripts/rtl_path_depth.py --tree 已有.tree.json  # 复用现成展开结果
#
#   省略 --tree 时本脚本自己完成展开：
#     1) 在 tops/dbg 下跑 `make -n <目标...>`（**dry-run，不综合**），从 yosys 那一行
#        取 -D 开关、-I 目录、源文件清单和顶层模块名；
#     2) 让 Verilator 展开成 AST（只做 parse/elaborate/inline/优化，**不综合、不映射
#        工艺、不做时序分析**）；
#     3) 挑 `*_deadAllScoped.tree.json` 里编号最小的那棵 —— 内联+死代码消除之后、
#        **调度之前**的扁平网表，本脚本的标定就基于它。
#
#   --from / --to 都是正则：--from 只让匹配的寄存器当路径起点，--to 只保留匹配的终点。
#   **--from 是量"新功能有没有埋长路"的关键**：排行对每个终点只留最长的一条，某个源头
#   自己的锥只要被同终点的旧长路盖住就永远排不上来，必须单独点名。
#
#   ⚠ 本脚本给 Verilator 加 `-Wno-ASSIGNIN`：alu.v 的 clk/rst 曾经写成 `inout`，
#     Verilator 会当成"给输入口赋值"直接 %Error 中止（2026-10-20 已由人改成 input）。
#     保留这个开关当兜底：SoC 里还有 gpio/SDRAM 等 inout 端口，别让端口方向的 wart
#     再把展开整个卡死 —— 分析只看组合路径，跟 inout 的驱动方向无关。
#
# 它给出什么 / 不给出什么
# ----------------------
#   给出：按估算"LUT 级数"排序的最长**寄存器到寄存器**组合路径，以及每条路径
#         的完整算子链（每个算子带 RTL 文件:行）。
#   不给：ns / fmax。那是综合与布线的事，本脚本不碰（见 AGENTS.md 第 1 条）。
#
# 代价模型是**估算**，绝对值偏保守（字级建模、不做位展开、存储器读按 mux 树
# 估），请当成"排序依据"，不要当 ns 用。真正可信的是路径的**走向**。
#
# 几个已经踩过、又在这里修掉的坑（改之前先看这里）
# ------------------------------------------------
#   1) `always @(posedge clk) if (ce) alu_res = alu_res_comb;` —— 时钟块里的
#      **阻塞**赋值仍然是寄存器。当成组合会把 alu_res -> 地址 -> 设备回读 ->
#      总线 -> ALU 连成一个不存在的环。（cpu_2bus_ver.v:325）
#   2) if/else-if 链、三目链、case 的分支是**互斥**的，综合出来是一级并行 mux，
#      不是 N 级级联。逐层 +1 会把 ALU 那个 16 路 case 算成 8 级。
#   3) mux 的 select 和 data 是**并行**的（取 max），不是串行（相加）。
#   4) 同一个条件语句在 Verilator lowering 后可能被嵌套复制好几份，
#      按 RTL 位置去重，否则 mux 级数重复计入。
#   5) `sel = 0; sel[X] = 1` 这种**部分位写入**读到自己时不算依赖（各 bit 独立），
#      否则会造出假自环 + 假的长链。
#
# 2026-10-09 校准：两个系统性偏差（改动都在这两个方向上）
# ------------------------------------------------
#   起因：这个脚本把 nextpnr 报的**真瓶颈排到了 #23**，据此做的优化决策全错。
#   对完 nextpnr 的输出，偏差正好是两个：
#
#   A) **不区分时钟沿** —— 原来只判断"是不是时钟块"，把 POS/NEG 扔了。
#      FPGA 里跨沿路径只有**半个周期**预算：
#          同沿 pos->pos / neg->neg : T
#          跨沿 pos->neg / neg->pos : T/2   → 等效 2 倍延迟
#      漏掉它，所有跨沿路径被系统性低估一半。
#      实测：nextpnr 的真临界路径是
#          soc.cu.mc.mpc(neg) -> soc.dm.rm_cnt/rm_code -> soc.dm.stop_reason(pos)
#      8.08 ns，1/(2×8.08ns) = 61.85 MHz，与 nextpnr 输出逐位吻合。
#      现在每条路径都标出 [起点沿▸终点沿]，并按 ×2 折算成"等效整周期深度"。
#      `--no-edge` 可关掉，用于 A/B 对照。
#
#      ⚠ 罚必须**在路径搜索里面**生效，不能"先求全局最长路、再看它的起点属于
#        哪个沿"：跨沿的**短**路径完全可能比同沿的长路径更紧。所以每个终点分
#        两桶各自独立求最长（同沿桶 / 跨沿桶），再取
#            eff = max( d_同沿 , 2 × d_跨沿 )
#        用 Analyzer._src_blocked 把不属于本桶的起点屏蔽掉。
#
#   B) **把可结合/交换的线性链按每节点一级算** —— 综合器对 &/|/^ 建的是
#      **平衡树**（N 个叶子 → ceil(log2 N) 级），与 AST 怎么嵌套无关。
#      Verilator 的 Dfg 会把 `case` 的互斥分支合并成一串线性 OR，于是 14 路
#      操作数总线 mux 被算成 8 级以上，长期霸占榜首。见 assoc_leaves()。
#
#   两个偏差的量化效果（同一棵树，-DDBG -DBUS_PIPE -DUSE_MULDIV -DUSE_USART）：
#      终点                校准前   校准后
#      cu_iret_addr         24       21（同沿）
#      slice0/1.state       23       19（同沿）
#      bctl.p_mem           12       11（同沿，第 16 位）
#      dm.s_cur / tx_data   23       14 → 跨沿，等效 28 → **#1/#2**
#      dm.stop_reason       11（#23） 8  → 跨沿，等效 16 → #10
#
#   顺带修掉的三个真 bug（都会让"起点"认不出来，进而让 A) 失效）：
#     * explain_var/explain_arr 原来先塞一个"变量自己当源"的默认值，再靠
#       `b > best[0]` 去顶 —— 被屏蔽的驱动深度很负，永远顶不掉那个 0，
#       于是变量把自己报成源，屏蔽形同虚设。改成从 None 起、只由驱动决定。
#     * ARRAYSEL 主干用的是 `if b > base`，路径**直接从一个寄存器出发**时
#       b == base == 0，带源名字的那条链会被丢掉。
#     * explain 的 memo 原来只按节点 id 做键，而 src_allow 是逐终点变的，
#       结果会跨终点泄漏。现在键里带上 src_allow。
#
# 与综合结果的交叉验证：tops/dbg/build/pnr_uart_muldiv.log 里有一条 nextpnr 的
# 真临界路径（soc.cu.alu_res -> ram_win_adapter -> dma -> rf.regs mux -> ALU ->
# 乘法 product_low），本脚本对当前默认构建给出的头名同样穿过
# CPU 总线 mux → ALU → 调试状态口 → DM，方向一致。

"""
rtl_path_depth.py --- 不综合，找 FPGA 设计里最长的组合路径。

输入是 Verilator 的 AST JSON dump（--debug --dump-tree-json 产出的某个 pass），
也可以不给 —— 脚本自己 `make -n` 取源清单/开关、再让 Verilator 展开（都不综合）。
输出是估算的"寄存器到寄存器"最长组合路径排行 + 每条路径的算子链。

做法：
  1. Verilator 只做 parse/elaborate/inline/优化，不做 FPGA 综合、不做工艺映射；
     它给出一棵已内联、已常量传播、已死代码消除的扁平 AST。
  2. 把 AST 里所有组合赋值（assign / always @(*) 里的 =）建成"变量 -> 驱动表达式"
     的依赖图；时序赋值（always @(posedge) 里的 <=）是路径的起点/终点。
  3. 对每个表达式节点估一个"LUT 级数"代价（见 COST），在依赖图上求最长路。

代价模型是**估算**，不是 ns。它的用途是给路径排序、指出瓶颈在哪一段 RTL，
不是替代时序分析。真正的 fmax 仍然只能由综合/布线给出。
"""
import json, sys, math, argparse, collections
import os, re, glob, shlex, shutil, subprocess, tempfile

# ---------------------------------------------------------------- 代价模型
def _reduce_levels(n):
    """n 个部分结果做规约（与/或）需要几级 LUT4。"""
    if n <= 1:
        return 0
    return math.ceil(math.log2(n))

def _mux_levels(n):
    """n:1 多路选择器几级。Gowin 的 LUT4 自带一个 4:1 mux。"""
    if n <= 1:
        return 0
    return max(1, math.ceil(math.log2(n) / 2.0 * 2) // 2 or 1) if n > 4 else 1

def mux_levels(n):
    if n <= 1: return 0
    if n <= 4: return 1
    if n <= 16: return 2
    if n <= 64: return 3
    if n <= 256: return 4
    return 4 + math.ceil(math.log2(n / 256.0) / 2.0)

BITWISE = {'AND', 'OR', 'XOR', 'NOT', 'LOGAND', 'LOGOR', 'LOGNOT', 'XNOR', 'NAND', 'NOR'}
WIRELIKE = {'CONCAT', 'EXTEND', 'REPLICATE', 'CAST', 'SEL', 'COND'}
CMP = {'EQ', 'NEQ', 'GT', 'GTE', 'LT', 'LTE', 'GTS', 'LTS', 'GT'}

# 可结合 + 可交换的按位/逻辑运算符。综合器对它们建的是**平衡树**：
# N 个叶子 → ceil(log2 N) 级，与 AST 里怎么线性嵌套**无关**。
# 必须拉平再算（见 assoc_leaves）。
ASSOC = {'AND', 'OR', 'XOR', 'LOGAND', 'LOGOR'}

# Verilator AST 里 sensitivity 的 edgeType 取值。POS/NEG 是真正的时钟沿。
EDGE_OF = {'POS': 'pos', 'NEG': 'neg'}

# 被屏蔽的路径起点用的极小深度（见 Analyzer._src_blocked）
_BLOCKED = -10 ** 6


def _has_src(chain):
    """链里有没有真正的起点（kind == 'src'）。

    没有 src 的链是**纯常量喂出来的**组合逻辑，它根本不是一条时序路径 ——
    没有发射寄存器就没有 setup 关系。校准时要靠它把"被屏蔽的源"和
    "常量分支"区分开：两者深度都不大，但后者必须被丢掉。"""
    return any(k == 'src' for k, _l, _loc, _d in chain)

def op_cost(t, w, dynamic_shift=False, sel_width=None):
    """返回该算子在 LUT 级数上的代价。w = 结果位宽。"""
    w = max(1, int(w or 1))
    if t in BITWISE:
        return 1
    if t in ('CONCAT', 'EXTEND', 'REPLICATE', 'CAST'):
        return 0
    if t == 'COND':
        return 1
    if t == 'SEL':
        # 常量下标的位选是纯走线；变量下标是 mux
        if sel_width is None:
            return 0
        return mux_levels(w)
    if t in ('EQ', 'NEQ'):
        return 1 + _reduce_levels(math.ceil(w / 4.0))
    if t in ('ADD', 'SUB'):
        return max(1, math.ceil(w / 4.0))          # 进位链，每级 4 bit
    if t in ('GT', 'GTE', 'LT', 'LTE', 'GTS', 'LTS'):
        return max(1, math.ceil(w / 4.0)) + 1      # 减法 + 看符号/零
    if t in ('SHIFTL', 'SHIFTR'):
        return 0 if not dynamic_shift else math.ceil(math.log2(w)) if w > 1 else 0
    if t in ('MUL', 'MULS', 'MULW'):
        return max(1, math.ceil(w / 4.0)) * 2
    if t in ('DIV', 'MOD', 'DIVS', 'MODS'):
        return max(1, w)
    if t in ('REDOR', 'REDAND', 'REDXOR'):
        return _reduce_levels(w)
    return 1


class Analyzer:
    def __init__(self, tree, meta=None, src_re=None):
        self.tree = tree
        self.index = {}
        self._build_index(tree)
        self.src_re = src_re          # 只让匹配的寄存器当起点（--from）
        self.filemap = {}
        if meta:
            for k, v in (meta.get('files') or {}).items():
                self.filemap[k] = v.get('filename', v) if isinstance(v, dict) else v

        self.cdepth = {}              # 组合深度（solve 前为空）
        self.arr_depth = {}           # 数组元素深度
        self.cond_delay = {}          # var -> [(cond_delay, rhs_node)]
        self.arr_delay = {}           # array var -> [(cond_delay, rhs_node)]
        self.seq_vars = set()         # 时序赋值的输出（路径起点/终点）
        self.seq_edge = {}            # 寄存器名 -> 'pos'/'neg'（时钟沿）
        self.src_allow = None         # 只允许这些沿的寄存器当路径起点（见 top_paths）
        self.seq_endpoints = []       # (lhs_var, rhs_node, is_seq, stmt, edge)
        self.clk_actives = []
        self._collect()

    # ---------------- AST 工具 ----------------
    def _build_index(self, n):
        if isinstance(n, dict):
            a = n.get('addr')
            if a and a not in self.index:
                self.index[a] = n
            for v in n.values():
                self._build_index(v)
        elif isinstance(n, list):
            for v in n:
                self._build_index(v)

    def deref(self, x):
        if isinstance(x, str) and len(x) > 2 and x[0] == '(' and x[-1] == ')':
            return self.index.get(x)
        return x if isinstance(x, dict) else None

    def one(self, x):
        """这个 AST 里 lhsp/rhsp/thenp/elsep 都是单元素 list。"""
        if isinstance(x, list):
            return self.deref(x[0]) if x else None
        return self.deref(x)

    @staticmethod
    def kids(n, *fields):
        out = []
        for f in fields:
            v = n.get(f)
            if isinstance(v, list):
                out.extend(x for x in v if isinstance(x, dict))
            elif isinstance(v, dict):
                out.append(v)
        return out

    def width(self, n):
        if n is None:
            return 1
        w = n.get('widthConst')
        if isinstance(w, int):
            return w
        dt = self.deref(n.get('dtypep'))
        if dt is None:
            return 1
        t = dt.get('type')
        if t == 'BASICDTYPE':
            rgba = dt.get('rangep') or []
            if not rgba:
                return 1
            r = rgba[0]
            l = self.const_val((r.get('leftp') or [None])[0])
            rr = self.const_val((r.get('rightp') or [None])[0])
            if l is None or rr is None:
                return 1
            return abs(int(l) - int(rr)) + 1
        if t == 'UNPACKARRAYDTYPE':
            return self.width({'dtypep': dt.get('refDTypep')})
        if t in ('REFDTYPE', 'MEMBERDTYPE') and dt.get('subDTypep'):
            return self.width({'dtypep': dt.get('subDTypep')})
        return 1

    def array_len(self, n):
        dt = self.deref(n.get('dtypep')) if n is not None else None
        if dt is None or dt.get('type') != 'UNPACKARRAYDTYPE':
            return None
        rgba = dt.get('rangep') or []
        if not rgba:
            return None
        r = rgba[0]
        l = self.const_val((r.get('leftp') or [None])[0])
        rr = self.const_val((r.get('rightp') or [None])[0])
        if l is None or rr is None:
            return None
        return abs(int(l) - int(rr)) + 1

    def cond_chain(self, n):
        """把 c1? a : c2? b : c3? c : d 这种**链**拉平。
        链上的分支互斥，综合出来是一级并行 mux，不是 N 级级联 —— 这是本模型
        与朴素'每层三目加一级'最大的差别，也是 ALU 那种 16 路 case 的关键。"""
        items = []
        cur = n
        guard = 0
        while isinstance(cur, dict) and cur.get('type') == 'COND' and guard < 512:
            guard += 1
            cs = self.kids(cur, 'condp')
            items.append((cs[0] if cs else None, self.one(cur.get('thenp'))))
            nxt = self.one(cur.get('elsep'))
            if not isinstance(nxt, dict):
                items.append((None, nxt))
                return items
            cur = nxt
        items.append((None, cur))
        return items

    def const_val(self, n):
        if not isinstance(n, dict) or n.get('type') != 'CONST':
            return None
        s = n.get('name', '')
        try:
            if "'" in s:
                _, rest = s.split("'", 1)
                base = rest[0]
                digits = rest[1:] or '0'
                return int(digits, {'h': 16, 'd': 10, 'b': 2, 'o': 8, 'x': 16, 'z': 16}.get(base, 10))
            return int(s, 0)
        except Exception:
            return None

    # ---------------- 收集赋值 ----------------
    def _collect(self):
        # AST 在这阶段是「作用域树」：MODULE.stmtsp -> TOPSCOPE.scopep -> SCOPE.blocksp
        # -> ACTIVE.stmtsp -> ALWAYS/IF/... 与其手工跟着作用域走，不如把 ACTIVE
        # 全都捞出来（按 addr 去重），每个 ACTIVE 自带 sentreep + stmtsp。
        actives = []
        seen = set()

        def rec(n):
            if isinstance(n, dict):
                if n.get('type') == 'ACTIVE' and n.get('addr') not in seen:
                    seen.add(n.get('addr'))
                    actives.append(n)
                for v in n.values():
                    rec(v)
            elif isinstance(n, list):
                for v in n:
                    rec(v)

        rec(self.tree)
        for a in actives:
            ck = self._active_is_clocked(a)
            if ck:
                self.clk_actives.append(a)
            self._walk_stmts(a.get("stmtsp") or [], ck, [], 0, self._active_edge(a))

    def _active_is_clocked(self, active):
        st = self.one(active.get('sentreep'))
        if not st:
            return False
        for item in self.kids(st, 'sensesp'):
            if item.get('edgeType') not in (None, 'COMBO'):
                return True
        return False

    def _active_edge(self, active):
        """这个 always 块的时钟沿：'pos' / 'neg' / None（不是沿触发的块）。

        ⚠ 为什么必须记它（2026-10-09 校准）
        ------------------------------------
        本脚本原来只判断"是不是时钟块"（_active_is_clocked），**把是哪个沿扔了**。
        但 FPGA 里跨沿路径只有**半个周期**的预算：
            同沿  pos->pos / neg->neg ：整周期 T
            跨沿  pos->neg / neg->pos ：半周期 T/2   ← 等效于 2 倍延迟
        漏掉这一条会让所有跨沿路径被系统性低估一半，排行完全失真。
        本仓库实测：nextpnr 报的真临界路径是
            soc.cu.mc.mpc(neg) -> soc.dm.rm_cnt -> rm_code -> soc.dm.stop_reason(pos)
        8.08 ns，折算 1/(2*8.08ns) = 61.85 MHz，与 nextpnr 输出逐位吻合；
        而本脚本当时把 stop_reason 排在 #23（11 级）—— 真瓶颈被完全埋掉。"""
        st = self.one(active.get('sentreep'))
        if not st:
            return None
        for item in self.kids(st, 'sensesp'):
            e = EDGE_OF.get(item.get('edgeType'))
            if e:
                return e
        return None

    def assoc_leaves(self, n, t):
        """把同类型（可结合+可交换）的运算链拉平成一堆叶子。

        ⚠ 为什么必须拉平（同日校准）
        ------------------------------------
        综合器对 `&`/`|`/`^` 建的是**平衡树**，级数 = ceil(log2(叶子数))，
        跟 AST 里嵌套成什么样无关。Verilator 的 Dfg 会把 `case` 的互斥分支
        合并成一串**线性** OR —— 照"每个 OR 节点 1 级"算，14 路操作数总线 mux
        会被算成 8 级以上，而实际只有 3~4 级。这是本模型第二大偏差，
        也是"操作数总线 mux"长期霸占榜首的原因。"""
        leaves, stack, guard = [], [n], 0
        while stack and guard < 200000:
            guard += 1
            cur = stack.pop()
            if isinstance(cur, dict) and cur.get('type') == t:
                ch = self.kids(cur, 'lhsp', 'rhsp')
                if ch:
                    stack.extend(reversed(ch))
                    continue
            leaves.append(cur)
        return leaves

    def _unwrap(self, x):
        """把 begin/end 包一层的东西摊开成语句列表。"""
        if not isinstance(x, list):
            return []
        while len(x) == 1 and isinstance(x[0], dict) and x[0].get('type') in ('BEGIN', 'NAMEDBLOCK'):
            x = x[0].get('stmtsp') or []
        return x

    def _walk_stmts(self, stmts, clocked, ctx, depth_stack, edge=None):
        """ctx: [(conds, mux_levels), ...] —— 由外到内的条件层。
        每层是"一组互斥条件 + 该层占几级 mux"；条件的深度和数据的深度是
        **并行**的（都进同一个 mux），所以最终要取 max 再按层数累加，
        绝不能把条件深度加到数据路径上。"""
        if not isinstance(stmts, list):
            stmts = [stmts]
        for s in stmts:
            if not isinstance(s, dict):
                continue
            t = s.get('type')
            if t == 'ACTIVE':
                ck = self._active_is_clocked(s)
                if ck:
                    self.clk_actives.append(s)
                self._walk_stmts(s.get('stmtsp') or [], ck, ctx, depth_stack, self._active_edge(s))
            elif t == 'ALWAYS':
                self._walk_stmts(s.get('stmtsp') or [], clocked, ctx, depth_stack, edge)
            elif t in ('ASSIGN', 'ASSIGNDLY', 'ASSIGNW'):
                self._record(s, clocked, ctx, edge)
            elif t == 'IF':
                links, cur = [], s
                while True:
                    links.append(cur)
                    es = self._unwrap(cur.get('elsesp'))
                    if len(es) == 1 and es[0].get('type') == 'IF':
                        cur = es[0]
                    else:
                        final_else = es
                        break
                conds = []
                for lk in links:
                    conds += self.kids(lk, 'condp')
                lvl = (s.get('loc'), conds, mux_levels(len(conds) + 1))
                nctx = ctx + [lvl]
                for lk in links:
                    self._walk_stmts(lk.get('thensp') or [], clocked, nctx, depth_stack + 1, edge)
                self._walk_stmts(final_else, clocked, nctx, depth_stack + 1, edge)
            elif t == 'CASE':
                conds = self.kids(s, 'exprp') + self.kids(s, 'condp')
                items = self.kids(s, 'itemsp')
                for it in items:
                    conds += self.kids(it, 'condsp')
                lvl = (s.get('loc'), conds, mux_levels(max(2, len(items) + 1)))
                nctx = ctx + [lvl]
                for it in items:
                    self._walk_stmts(it.get('stmtsp') or [], clocked, nctx, depth_stack + 1, edge)
            elif t in ('BEGIN', 'NAMEDBLOCK', 'GENBLOCK', 'SCOPE', 'VARSCOPE',
                       'LOOP', 'WHILE'):
                self._walk_stmts(s.get('stmtsp') or [], clocked, ctx, depth_stack, edge)
            else:
                sub = s.get('stmtsp')
                if isinstance(sub, list):
                    self._walk_stmts(sub, clocked, ctx, depth_stack, edge)

    def _ctx_terms(self, ctx):
        """把条件层表压成 (条件节点, 该条件到输出还要穿几级 mux) 列表 + 数据侧要穿的级数。"""
        # 同一个条件语句在 AST 里可能被嵌套复制（Verilator 的 lowering 会这么干），
        # 一条路径不可能两次穿过同一个语句 —— 按语句 addr 去重，否则 mux 级数会
        # 被重复计入（实测 decode_addr 的 case 被算了 5 次）。
        terms, tail, seen = [], 0, set()
        for addr, conds, ml in reversed(ctx):
            # 条件节点是同一个对象 -> 这些"层"其实是 Verilator lowering 时对同一条
            # 条件语句的克隆，一条时序路径只会穿过它一次，不能重复计 mux 级数。
            ids = {(c.get('loc') or '') for c in conds}
            if addr in seen or (ids and ids <= seen):
                continue
            seen.add(addr)
            seen |= ids
            tail += ml
            for c in conds:
                terms.append((c, tail))
        return terms, tail

    def drv_depth(self, terms, tail, rhs, ign, memo):
        b = self.expr_depth(rhs, memo, ign) + tail
        for c, sh in terms:
            v = self.expr_depth(c, memo, ign) + sh
            if v > b:
                b = v
        return b

    def max_depth(self, xs):
        return max(xs) if xs else 0

    def lhs_vars(self, lhs):
        """把 LHS 表达式拆成它写入的根变量名列表。"""
        if not isinstance(lhs, dict):
            return []
        t = lhs.get('type')
        if t == 'VARREF':
            if lhs.get('access') == 'WR' or True:
                return [lhs.get('name')]
        if t == 'ARRAYSEL':
            for f in self.kids(lhs, 'fromp'):
                return self.lhs_vars(f)
            return []
        if t in ('SEL', 'EXTEND'):
            for f in self.kids(lhs, 'fromp', 'lhsp'):
                return self.lhs_vars(f)
            return []
        if t in ('CONCAT',):
            out = []
            for f in self.kids(lhs, 'lhsp', 'rhsp'):
                out.extend(self.lhs_vars(f))
            return out
        out = []
        for f in self.kids(lhs, 'lhsp', 'rhsp', 'fromp'):
            out.extend(self.lhs_vars(f))
        return out

    def lhs_is_array_elem(self, lhs):
        if not isinstance(lhs, dict):
            return False
        if lhs.get('type') == 'ARRAYSEL':
            return True
        for f in self.kids(lhs, 'lhsp', 'rhsp', 'fromp'):
            if self.lhs_is_array_elem(f):
                return True
        return False

    def _record(self, stmt, clocked, ctx, edge=None):
        rhs = self.one(stmt.get('rhsp'))
        if not isinstance(rhs, dict):
            return
        lhs = self.one(stmt.get('lhsp'))
        names = self.lhs_vars(lhs)
        if not names:
            return
        is_arr = self.lhs_is_array_elem(lhs)
        # 时序 vs 组合 —— 这里有个坑：
        #   `always @(posedge clk) if (ce) alu_res = alu_res_comb;` 用的是**阻塞**
        #   赋值，但 alu_res 仍然是寄存器（cpu_2bus_ver.v:325）。若把它当组合，
        #   整条 alu_res -> 地址 -> 设备回读 -> 总线 -> ALU 的链会连成一个假环。
        #   所以：**时钟块里的赋值一律算寄存器**，只有函数/任务内联出来的
        #   __Vfunc_/__Vtask_ 临时量例外（它们是喂给触发器的纯组合逻辑）。
        # ⚠ 守卫条件对**时序**赋值同样重要，必须一起算出来（见下面 sequential 分支）。
        #   原来是只在组合分支里算的，等于把时钟块的 if/case 条件整个丢掉。
        terms, tail = self._ctx_terms(ctx)
        for nm in names:
            is_tmp = nm.startswith('__Vfunc_') or nm.startswith('__Vtask_')
            sequential = clocked and (stmt.get('type') == 'ASSIGNDLY' or not is_tmp)
            if sequential:
                self.seq_vars.add(nm)
                # ⚠⚠ 守卫条件必须跟着终点一起记（2026-10-09，第三次校准）
                # ------------------------------------------------------------
                #   `always @(posedge clk) if (c) q <= d;` 综合出来不是"d 进 q"，
                #   而是 **q 带一个 CE 脚 = c**。所以进 q 的时序路径是
                #         max( d 的路径 , c 的路径 )
                #   —— 这正是 yosys 的 opt_dff 系列会做的事。
                #
                #   原来这里只记 rhs、把 ctx 丢了，于是"D 很短但 enable 很长"的
                #   寄存器深度被算成 ≈0。nextpnr 前后报过的**三条**真临界路径
                #   全都栽在这上面：
                #       soc.cu.pc.data.CE        （分支条件折进 PC 使能）
                #       soc.dm.stop_reason       （dbg_mpc != mpc_prev 等条件）
                #       soc.cu.au.div_unit.quotient.CE（除法器的收商条件）
                #   修复后它们才会第一次出现在排行里。
                self.seq_endpoints.append((nm, rhs, True, stmt, edge, terms, tail))
                if edge:
                    self.seq_edge[nm] = edge
            else:
                # 部分位写入（sel[X]=1 / mem[a][7:0]=v）读到自己时不能算依赖：
                # 各 bit 是独立的，综合出来是并列的，串起来会造出不存在的链
                # 和一个假的自环（solve 不收敛就是这么来的）。
                ign = nm if (lhs is not None and lhs.get('type') != 'VARREF') else None
                rec = (terms, tail, rhs, ign)
                if is_arr:
                    self.arr_delay.setdefault(nm, []).append(rec)
                else:
                    self.cond_delay.setdefault(nm, []).append(rec)

    # ---------------- 表达式深度（用于不动点迭代） ----------------
    def expr_depth(self, n, memo=None, ign=None):
        if memo is None:
            memo = {}
        if not isinstance(n, dict):
            return 0
        key = (id(n), ign)
        if key in memo:
            return memo[key]
        memo[key] = 0
        t = n.get('type')
        d = 0
        if t == 'CONST':
            d = 0
        elif t == 'VARREF':
            d = 0 if n.get('name') == ign else self.cdepth.get(n.get('name'), 0)
        elif t == 'ARRAYSEL':
            frm = self.kids(n, 'fromp')
            base = 0
            for f in frm:
                if f.get('type') == 'VARREF':
                    base = max(self.arr_depth.get(f.get('name'), 0),
                               self.cdepth.get(f.get('name'), 0))
                else:
                    base = max(base, self.expr_depth(f, memo, ign))
            idx = self.kids(n, 'bitp', 'lsbp')
            ilvl = max([self.expr_depth(i, memo, ign) for i in idx] or [0])
            alen = self.array_len(frm[0]) if frm else None
            d = base + mux_levels(alen or 2) + (0 if all(i.get('type') == 'CONST' for i in idx) else 0)
        elif t == 'SEL':
            frm = self.kids(n, 'fromp')
            base = max([self.expr_depth(f, memo, ign) for f in frm] or [0])
            lsb = self.kids(n, 'lsbp')
            dyn = not all(i.get('type') == 'CONST' for i in lsb)
            w = self.width(n)
            fw = self.width(frm[0]) if frm else 1
            d = base + (mux_levels(fw) if dyn else 0)
        elif t == 'COND':
            items = self.cond_chain(n)
            d = max([self.expr_depth(c, memo, ign) for c, _ in items if isinstance(c, dict)] +
                    [self.expr_depth(v, memo) for _, v in items if isinstance(v, dict)] or [0])
            d += mux_levels(len(items))
        elif t in ASSOC:
            # 可结合/可交换：拉平后按平衡树算（N 个叶子 → ceil(log2 N) 级），
            # 而不是"每个 AST 节点 1 级"。见 assoc_leaves 的说明。
            lv = self.assoc_leaves(n, t)
            if len(lv) > 1:
                d = max([self.expr_depth(x, memo, ign) for x in lv] or [0])
                d += _reduce_levels(len(lv))
            else:
                d = max([self.expr_depth(c, memo, ign)
                         for c in self.kids(n, 'lhsp', 'rhsp')] or [0]) + 1
        elif t in ('CONCAT',):
            d = max([self.expr_depth(c, memo, ign) for c in self.kids(n, 'lhsp', 'rhsp')] or [0])
        elif t in ('EXTEND', 'REPLICATE', 'NOT', 'LOGNOT', 'REDOR', 'REDAND', 'REDXOR', 'NEGATE'):
            d = max([self.expr_depth(c, memo, ign) for c in self.kids(n, 'lhsp', 'rhsp')] or [0])
            d += op_cost(t, self.width(n))
        else:
            ch = self.kids(n, 'lhsp', 'rhsp')
            d = max([self.expr_depth(c, memo, ign) for c in ch] or [0])
            dyn = False
            if t in ('SHIFTL', 'SHIFTR'):
                sh = self.kids(n, 'rhsp')
                dyn = not all(i.get('type') == 'CONST' for i in sh)
            d += op_cost(t, self.width(n), dyn)
        memo[key] = d
        return d

    # ---------------- 不动点 ----------------
    def solve(self, max_iter=1500, verbose=False):
        self.cdepth = collections.defaultdict(int)
        self.arr_depth = collections.defaultdict(int)
        for it in range(max_iter):
            changed = False
            memo = {}
            for var, lst in list(self.cond_delay.items()):
                best = self.cdepth[var]
                for terms, tail, rhs, ign in lst:
                    v = self.drv_depth(terms, tail, rhs, ign, memo)
                    if v > best:
                        best = v
                if best > self.cdepth[var]:
                    self.cdepth[var] = best
                    changed = True
            for var, lst in list(self.arr_delay.items()):
                best = self.arr_depth[var]
                for terms, tail, rhs, ign in lst:
                    v = self.drv_depth(terms, tail, rhs, ign, memo)
                    if v > best:
                        best = v
                if best > self.arr_depth[var]:
                    self.arr_depth[var] = best
                    changed = True
            if not changed:
                if verbose:
                    print(f"[solve] converged after {it+1} iterations", file=sys.stderr)
                return it + 1
        print(f"[solve] 注意：{max_iter} 轮未收敛 —— 图里有组合环"
              f"（本仓库实测是 soc.perr_set <-> dma.perr 这条反馈），或链路极长。"
              f" topN 排行用的是 explain() 的简单路径，不受影响。", file=sys.stderr)
        return max_iter

    # ---------------- 路径重建 ----------------
    @staticmethod
    def _mk(kind, label, loc, d):
        return (kind, label, loc, d)

    def _pick(self, cands):
        cands = [c for c in cands if c]
        if not cands:
            return 0, ()
        # 排序键：**先要有起点，再看深度，最后看链路长度**。
        #   * 没有起点的候选是"纯常量喂出来的逻辑"，它压根不是一条时序路径
        #     （没有发射寄存器就没有 setup 关系），必须先淘汰 —— 否则它会把
        #     被 _src_blocked 屏蔽掉的源"顶掉"，让分桶失效；
        #   * 深度相同时取链路更长的，保住源名字（launch_reg 靠它认时钟沿）。
        return max(cands, key=lambda x: (_has_src(x[1]), x[0], len(x[1])))

    def explain(self, n, stack=None, memo=None, ign=None):
        """返回 (深度, 链路)。链路元素 = (类别, 名字, RTL位置, 累计深度)，
        累计深度就是为了让"链路上每一步"和"报出来的总深度"对得上。"""
        if memo is None:
            memo = {}
        if stack is None:
            stack = set()
        if not isinstance(n, dict):
            return 0, ()
        # ⚠ memo 的键必须带上当前生效的起点过滤（src_allow）：top_paths 对每个
        #   终点都要换一次过滤（同沿桶 / 跨沿桶），只按节点 id 缓存会让上一个
        #   终点的结果泄漏到下一个 —— 实测那样会把所有同沿路径压成 0。
        key = (id(n), ign, self._allow_key())
        if key in memo:
            return memo[key]
        if key in stack:
            return 0, (self._mk('cycle', '(组合环)', '', 0),)
        stack.add(key)
        t = n.get('type')
        loc = self.pretty_loc(n)
        sub = lambda x: self.explain(x, stack, memo, ign)

        if t == 'CONST':
            res = (0, ())
        elif t == 'VARREF':
            b, c = self.explain_var(n.get('name'), stack, memo, ign)
            res = (b, c + (self._mk('net', n.get('name'), loc, b),))
        elif t == 'ARRAYSEL':
            frm = self.kids(n, 'fromp')
            base, chain = 0, ()
            for f in frm:
                b, c = (self.explain_arr(f.get('name'), stack, memo, ign)
                        if f.get('type') == 'VARREF' else sub(f))
                # ⚠ 不能只写 `b > base`：路径**直接从一个寄存器出发**时 b=0，
                #   而"来自常量"的候选也是 0，`>` 会把带源名字的那条链丢掉，
                #   于是 launch_reg 认不出起点、跨沿校准失效。
                if b > base or (b == base and not chain and c):
                    base, chain = b, c
            for i in self.kids(n, 'bitp', 'lsbp'):
                b, c = sub(i)
                if b > base or (b == base and not chain and c):
                    base, chain = b, c
            alen = self.array_len(frm[0]) if frm else None
            ml = mux_levels(alen or 2)
            d = base + ml
            res = (d, chain + (self._mk('mux', f'{alen or "?"}:1 数组读', loc, d),)) \
                if ml else (base, chain)
        elif t == 'SEL':
            base, chain = self._pick([sub(f) for f in self.kids(n, 'fromp')])
            lsb = self.kids(n, 'lsbp')
            if not all(i.get('type') == 'CONST' for i in lsb):
                for i in lsb:
                    b, c = sub(i)
                    if b > base:
                        base, chain = b, c
                frm = self.kids(n, 'fromp')
                ml = mux_levels(self.width(frm[0]) if frm else 1)
                d = base + ml
                res = (d, chain + (self._mk('mux', '变量位选', loc, d),))
            else:
                res = (base, chain)
        elif t == 'COND':
            items = self.cond_chain(n)
            cands = []
            for c, v in items:
                if isinstance(c, dict):
                    cands.append(sub(c))
                if isinstance(v, dict):
                    cands.append(sub(v))
            base, chain = self._pick(cands)
            ml = mux_levels(len(items))
            d = base + ml
            res = (d, chain + (self._mk('mux', f'{len(items)}路条件选择', loc, d),)) \
                if ml else (base, chain)
        elif t in ASSOC:
            # 与 expr_depth 里的同名分支必须**逐位一致**，否则打印出来的链路
            # 累加值与报出的总深度对不上（这是本脚本最容易走偏的地方）。
            lv = self.assoc_leaves(n, t)
            if len(lv) > 1:
                base, chain = self._pick([sub(x) for x in lv])
                d = base + _reduce_levels(len(lv))
                res = (d, chain + (self._mk(t.lower(), f'{len(lv)}项{t}树', loc, d),))
            else:
                base, chain = self._pick([sub(c) for c in self.kids(n, 'lhsp', 'rhsp')])
                d = base + 1
                res = (d, chain + (self._mk(t.lower(), f'{t} w={self.width(n)}', loc, d),))
        elif t == 'CONCAT':
            res = self._pick([sub(c) for c in self.kids(n, 'lhsp', 'rhsp')])
        elif t in ('EXTEND', 'REPLICATE', 'NOT', 'LOGNOT', 'REDOR', 'REDAND',
                   'REDXOR', 'NEGATE', 'CAST'):
            base, chain = self._pick([sub(c) for c in self.kids(n, 'lhsp', 'rhsp')])
            d = base + op_cost(t, self.width(n))
            res = (d, chain + (self._mk(t.lower(), f'{t} w={self.width(n)}', loc, d),))
        else:
            base, chain = self._pick([sub(c) for c in self.kids(n, 'lhsp', 'rhsp')])
            dyn = False
            if t in ('SHIFTL', 'SHIFTR'):
                dyn = not all(i.get('type') == 'CONST' for i in self.kids(n, 'rhsp'))
            cost = op_cost(t, self.width(n), dyn)
            d = base + cost
            res = (d, chain + (self._mk(t.lower(), f'{t} w={self.width(n)}', loc, d),)) \
                if cost else (base, chain)
        stack.discard(key)
        memo[key] = res
        return res

    def _allow_key(self):
        """当前 src_allow 的可哈希形式（进 memo 的键）。"""
        if self.src_allow is None:
            return None
        return tuple(sorted('?' if x is None else x for x in self.src_allow))

    def _src_blocked(self, name):
        """这个"无驱动变量"（寄存器或输入口）可以当路径起点吗？

        top_paths 按**允许的时钟沿**分两遍求最长路：一遍只让同沿的源当起点
        （罚 1 倍），一遍只让跨沿的源当起点（罚 2 倍）。屏蔽掉的源返回一个极小
        深度，于是那条分支永远竞争不过别人 —— 这样求出来的最长路**一定**落在
        允许的那一类起点上，而不是"先求全局最长、再看它的起点属于哪一类"。
        后者是错的：跨沿的短路径完全可能比同沿的长路径更紧（它只有半周期）。

        --from 的过滤也走这里：匹配不上的源一律按 _BLOCKED 处理，于是每个终点
        求出来的最长路都**必须**从这个源头出发 —— 这就是"单独量某个源头自己的
        锥有多深"的办法（排行对每个终点只留最长一条，别的源头会被盖住）。"""
        if self.src_re is not None and not self.src_re.search(name):
            return True
        if self.src_allow is None:
            return False
        return self.seq_edge.get(name) not in self.src_allow

    def explain_var(self, name, stack, memo, ign=None):
        if name in stack or name == ign:
            return 0, ()
        drv = self.cond_delay.get(name)
        if not drv:
            if self._src_blocked(name):
                return _BLOCKED, ()
            return 0, (self._mk('src', name, '', 0),)
        stack.add(name)
        # ⚠ 起点**不能**先塞一个"变量自己当源"再靠 `b > best[0]` 去顶它：
        #   被 _src_blocked 屏蔽掉的驱动深度是 _BLOCKED（很负），永远顶不掉
        #   那个 0 —— 于是变量会把自己报成源，屏蔽形同虚设，跨沿分桶失效。
        #   必须从 None 起，只由驱动决定；驱动链都没留下名字时才用变量名兜底。
        best = None
        for terms, tail, rhs, d_ign in drv:
            b, c = self.explain(rhs, stack, memo, d_ign)
            b += tail
            for cond, sh in terms:
                vb, vc = self.explain(cond, stack, memo, d_ign)
                if vb + sh > b:
                    b, c = vb + sh, vc
            if best is None or b > best[0]:
                best = (b, c)
        stack.discard(name)
        if best is None:
            best = (_BLOCKED, ())
        elif not _has_src(best[1]) and not self._src_blocked(name):
            best = (best[0], (self._mk('src', name, '', 0),) + best[1])
        return best

    def explain_arr(self, name, stack, memo, ign=None):
        key = 'ARR:' + name
        if key in stack:
            return 0, ()
        drv = self.arr_delay.get(name)
        if not drv:
            if self._src_blocked(name):
                return _BLOCKED, ()
            return 0, (self._mk('src', name + '[..]', '', 0),)
        stack.add(key)
        # ⚠ 起点**不能**先塞一个"变量自己当源"再靠 `b > best[0]` 去顶它：
        #   被 _src_blocked 屏蔽掉的驱动深度是 _BLOCKED（很负），永远顶不掉
        #   那个 0 —— 于是变量会把自己报成源，屏蔽形同虚设，跨沿分桶失效。
        #   必须从 None 起，只由驱动决定；驱动链都没留下名字时才用变量名兜底。
        best = None
        for terms, tail, rhs, d_ign in drv:
            b, c = self.explain(rhs, stack, memo, d_ign)
            b += tail
            for cond, sh in terms:
                vb, vc = self.explain(cond, stack, memo, d_ign)
                if vb + sh > b:
                    b, c = vb + sh, vc
            if best is None or b > best[0]:
                best = (b, c)
        stack.discard(key)
        if best is None:
            best = (_BLOCKED, ())
        elif not _has_src(best[1]) and not self._src_blocked(name):
            best = (best[0], (self._mk('src', name + '[..]', '', 0),) + best[1])
        return best

    def explain_drv(self, rhs, terms, tail, memo, ign=None):
        """带**守卫条件**的时序终点求值：max(rhs 的链路, 各条件 的链路)。

        与 drv_depth() 是同一个式子的"带链路"版本 —— drv_depth 用在不打链路的
        不动点（solve）里，这个用在排行（top_paths）里。两个必须保持一致，
        否则 solve 出来的 cdepth 和 explain 报的深度会打架。"""
        b, c = self.explain(rhs, set(), memo, ign)
        b += tail
        for cond, sh in terms:
            vb, vc = self.explain(cond, set(), memo, ign)
            if vb + sh > b:
                b, c = vb + sh, vc
        return b, c

    def pretty_loc(self, n):
        loc = n.get('loc') or ''
        if not loc or ',' not in loc:
            return loc
        fid, rest = loc.split(',', 1)
        fn = self.filemap.get(fid)
        if not fn:
            return loc
        import os
        return f'{os.path.normpath(os.path.join("tops/dbg", fn))}:{rest}'

    # ---------------- 排行 ----------------
    def launch_reg(self, chain):
        """链路里第一个"是寄存器"的变量 —— 它是这条路径的发射端。
        链路第 0 元素就是最深处的源（见文件头 _mk 的说明），所以从头扫。"""
        for _k, label, _loc, _cum in chain:
            nm = label.split('[')[0]
            if nm in self.seq_edge:
                return nm
        return None

    def top_paths(self, topN=20, edge_penalty=True, dst_re=None, min_eff=0):
        """按**等效整周期深度**排序。

        跨沿路径（pos->neg / neg->pos）在 FPGA 里只有半个周期预算，所以按 ×2 计。
        关键是**罚在搜索里面**，不是"先求全局最长路、再看它的起点是哪个沿"：

            eff(终点) = max( d_同沿 , 2 * d_跨沿 )

        两条分桶的路各自独立求最长（用 _src_blocked 把另一类起点屏蔽掉）。
        按"全局最长路再乘 2"是错的 —— 一条跨沿的**短**路径完全可能比同沿的
        长路径更紧。本仓库实测就栽在这上面：nextpnr 报的真瓶颈是
            soc.cu.mc.mpc(neg) -> soc.dm.rc_cnt/rm_code -> soc.dm.stop_reason(pos)
        8.08 ns（半周期）→ 61.85 MHz，而按"全局最长路"求它是 pos->pos 的
        bp_reason 那条 11 级，跨沿那条根本轮不到出头。"""
        memo_same, memo_cross = {}, {}
        rows = []
        for nm, rhs, _, stmt, cap, terms, tail in self.seq_endpoints:
            if dst_re is not None and not dst_re.search(nm):
                continue
            if cap is None:
                self.src_allow = None            # 沿未知：不过滤，按同沿处理
            else:
                self.src_allow = {cap, None}     # 同沿寄存器 + 沿未知的输入口
            d, chain = self.explain_drv(rhs, terms, tail, memo_same)
            cross = False
            # ⚠ "有没有起点"必须在**选桶的时候**判，不能等选完再判：
            #   源全被屏蔽时，纯常量喂出来的逻辑照样能把各级算子累加出一个很大的
            #   深度（实测跨沿桶能给出 21 而链里一个 src 都没有）。先按 `2*d2 > d1`
            #   选桶、再查 src，就会把这个假深度选中、然后清零，把同沿桶那条**真的**
            #   21 级路径一起丢掉。
            if not _has_src(chain):
                d, chain = 0, ()
            if edge_penalty and cap:
                self.src_allow = {'neg' if cap == 'pos' else 'pos'}
                d2, ch2 = self.explain_drv(rhs, terms, tail, memo_cross)
                self.src_allow = None
                if _has_src(ch2) and 2 * d2 > d:
                    d, chain, cross = d2, ch2, True
            self.src_allow = None
            if d < 0:
                d, chain = 0, ()
            eff = 2 * d if cross else d
            launch = self.launch_reg(chain)
            le = self.seq_edge.get(launch)
            rows.append((eff, d, nm, chain, launch, le, cap, cross))
        rows.sort(key=lambda x: -x[0])
        seen = set()
        out = []
        for r in rows:
            if r[0] < min_eff:
                break                      # 已按等效深度降序
            key = r[2]
            if key in seen:
                continue
            seen.add(key)
            out.append(r)
            if len(out) >= topN:
                break
        return out


# ---------------------------------------------------------------- 自动展开
# **不综合**：`make -n` 只做 dry-run（打印命令、不执行），从 yosys 那一行取事实；
# Verilator 只做 parse/elaborate/inline/优化。全程不碰 yosys/nextpnr/gowin_pack。
def _make_plan(mdir, make_args):
    """跑 `make -n <args>`，从 yosys 命令行取 (-D 开关, -I 目录, 源文件, 顶层模块)。"""
    try:
        p = subprocess.run(['make', '-n', *make_args], cwd=mdir,
                           text=True, capture_output=True)
    except FileNotFoundError:
        raise SystemExit("找不到 make（本脚本靠 `make -n` 取源清单；检查 PATH）")
    if p.returncode != 0:
        raise SystemExit(f"`make -n {' '.join(make_args)}` 失败（在 {mdir}）：\n"
                         f"{p.stdout[-3000:]}\n{p.stderr[-3000:]}")
    lines = p.stdout.splitlines()
    i = next((k for k, l in enumerate(lines) if l.lstrip().startswith('yosys ')), None)
    if i is None:
        raise SystemExit(f"`make -n {' '.join(make_args)}` 的输出里没有 yosys 命令行；"
                         f"检查目标/变量名（本脚本默认 --build full）")
    # makefile 里的长命令会以 "…; \" 续行，先拼回一条
    parts = []
    for k in range(i, len(lines)):
        ln = lines[k].lstrip() if k == i else lines[k]
        if ln.rstrip().endswith('\\'):
            parts.append(ln.rstrip()[:-1].rstrip())
            continue
        parts.append(ln.rstrip())
        break
    toks = shlex.split(' '.join(parts))

    defs, incs, srcs, script, k = [], [], [], None, 0
    while k < len(toks):
        t = toks[k]
        if t == '-D' and k + 1 < len(toks):
            defs.append(toks[k + 1]); k += 2; continue
        if t.startswith('-D') and len(t) > 2:
            defs.append(t[2:])
        elif t == '-p' and k + 1 < len(toks):
            script = toks[k + 1]; k += 2; continue
        k += 1
    if script is None:
        raise SystemExit("yosys 命令行里没有 -p 脚本，无法确定源文件清单")

    st = shlex.split(script)
    top, k = None, 0
    while k < len(st):
        t = st[k]
        if t == '-I' and k + 1 < len(st):
            incs.append(st[k + 1]); k += 2; continue
        if t.startswith('-I') and len(t) > 2:
            incs.append(t[2:])
        elif t == '-D' and k + 1 < len(st):
            defs.append(st[k + 1]); k += 2; continue
        elif t.startswith('-D') and len(t) > 2:
            defs.append(t[2:])
        elif t == '-top' and k + 1 < len(st):
            top = st[k + 1]; k += 2; continue
        elif not t.startswith('-') and t.endswith('.v'):
            srcs.append(t)
        k += 1
    if not srcs:
        raise SystemExit("没能从 yosys 的 read_verilog 里取到源文件")
    return (list(dict.fromkeys(defs)), list(dict.fromkeys(incs)),
            list(dict.fromkeys(srcs)), top)


def build_tree(root, make_args, objdir=None, top=None):
    """展开成 Verilator AST：返回 (tree_json 路径, 说明字符串)。"""
    mdir = os.path.join(root, 'tops', 'dbg')
    if not os.path.isdir(mdir):
        raise SystemExit(f"找不到 {mdir} —— 本脚本要放在仓库的 scripts/ 下")
    defs, incs, srcs, auto_top = _make_plan(mdir, make_args)
    top = top or auto_top
    if not top:
        raise SystemExit("没能从 synth 命令行确定顶层模块名，请用 --top 指定")
    objdir = objdir or os.path.join(tempfile.gettempdir(), 'rtl_path_depth')
    # 每次清空：上一次（可能是别的 -D 配置）的 pass 文件绝不能混进来
    shutil.rmtree(objdir, ignore_errors=True)
    os.makedirs(objdir, exist_ok=True)
    print(f"# 展开 RTL（make -n {' '.join(make_args)} + verilator，不综合）…",
          file=sys.stderr, flush=True)
    cmd = ['verilator', '--lint-only', '--debug', '--dump-tree-json',
           '--top-module', top, '-Wno-fatal', '-Wno-ASSIGNIN',
           *[f'-D{d}' for d in defs], *[f'-I{i}' for i in incs],
           '--Mdir', objdir, *srcs]
    log = os.path.join(objdir, 'verilator.log')
    try:
        with open(log, 'w') as f:
            p = subprocess.run(cmd, cwd=mdir, stdout=f, stderr=subprocess.STDOUT)
    except FileNotFoundError:
        raise SystemExit("找不到 verilator（检查 PATH / 先 source oss-cad-suite 的 environment）")
    if p.returncode != 0:
        with open(log, errors='replace') as f:
            tail = f.read()[-4000:]
        raise SystemExit(f"verilator 展开失败（退出码 {p.returncode}），日志 {log}：\n{tail}")
    trees = sorted(glob.glob(os.path.join(objdir, '*_deadAllScoped.tree.json')))
    if not trees:
        raise SystemExit(f"verilator 跑完了，但 {objdir} 里没有 *_deadAllScoped.tree.json")
    plan = (f"配置: make {(' '.join(make_args))} → 顶层 {top}；"
            f"{len(srcs)} 个源文件；-D {' '.join(defs)}")
    return trees[0], plan          # 编号最小 = 内联+死代码消除后、调度前


def main():
    ap = argparse.ArgumentParser(
        description='不综合，估算 RTL 里最长的组合路径（寄存器 → 寄存器）。')
    ap.add_argument('--tree', help='已展开的 Verilator tree json；省略则本脚本自己展开')
    ap.add_argument('--meta', help='tree.meta.json（省略则自动找同目录的）')
    ap.add_argument('--build', nargs='*', metavar='MAKE_ARG', default=None,
                    help='省略 --tree 时传给 make -n 的目标/变量（默认: full）')
    ap.add_argument('--objdir', help='Verilator 展开目录（默认 /tmp/rtl_path_depth，每次清空）')
    ap.add_argument('--top', help='顶层模块名（默认从 make 的 synth 命令行取）')
    ap.add_argument('--topN', type=int, default=10)
    ap.add_argument('--brief', action='store_true', help='一行一条（只看长度时用）')
    ap.add_argument('--from', dest='src_re', metavar='REGEX',
                    help='只让名字匹配的寄存器当路径起点')
    ap.add_argument('--to', dest='dst_re', metavar='REGEX',
                    help='只保留名字匹配的终点')
    ap.add_argument('--min', dest='min_eff', type=int, default=1, metavar='N',
                    help='等效深度小于 N 的不打印（默认 1；0 = 全打）')
    ap.add_argument('--full', action='store_true', help='打印完整链路（默认只看最后 16 步）')
    ap.add_argument('--verbose', action='store_true')
    ap.add_argument('--no-edge', action='store_true',
                    help='关掉跨沿 ×2 校准（用于 A/B 对照）')
    a = ap.parse_args()

    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    if a.tree:
        tree_path, plan = a.tree, "复用现成的 tree json（本次未重新展开）"
    else:
        tree_path, plan = build_tree(root, a.build or ['full'], a.objdir, a.top)
    meta_path = a.meta
    if not meta_path:
        cand = sorted(glob.glob(os.path.join(os.path.dirname(tree_path),
                                             '*.tree.meta.json')))
        meta_path = cand[0] if cand else None

    tree = json.load(open(tree_path))
    meta = json.load(open(meta_path)) if meta_path else None
    an = Analyzer(tree, meta, src_re=re.compile(a.src_re) if a.src_re else None)
    if a.verbose:
        an.solve(verbose=True)

    npos = sum(1 for v in an.seq_edge.values() if v == 'pos')
    nneg = sum(1 for v in an.seq_edge.values() if v == 'neg')
    print(f"# {plan}")
    print(f"# 树: {tree_path}" + ("" if meta_path else "（无 meta，文件行号不可读）"))
    if a.src_re:
        print(f"# 只看从 /{a.src_re}/ 出发的锥")
    if a.dst_re:
        print(f"# 只看终点 /{a.dst_re}/")
    print(f"# 组合赋值目标 {len(an.cond_delay)} 个变量 / 时序赋值终点 {len(an.seq_endpoints)} 条")
    print(f"# 已知时钟沿的寄存器 {len(an.seq_edge)} 个（posedge {npos} / negedge {nneg}）；"
          f"跨沿路径按 ×2 折算"
          + ("（--no-edge：已关闭）" if a.no_edge else ""))

    rows = an.top_paths(a.topN, edge_penalty=not a.no_edge,
                        dst_re=re.compile(a.dst_re) if a.dst_re else None,
                        min_eff=a.min_eff)
    if not rows:
        print("\n# 没有满足条件的路径（试试 --min 0，或放宽 --from/--to）")
        return

    if a.brief:
        print(f"\n{'#':>3} {'等效':>4} {'原始':>5}  {'沿':<9} 起点 -> 终点")
        for i, (eff, d, nm, chain, launch, le, cap, cross) in enumerate(rows, 1):
            raw = f"{d}×2" if cross else str(d)
            print(f"{i:>3} {eff:>4} {raw:>5}  {le or '?'}▸{cap or '?'}    "
                  f"{launch or '?'} -> {nm}")
        return

    for i, (eff, d, nm, chain, launch, le, cap, cross) in enumerate(rows, 1):
        if cross:
            head = f"=== #{i}  等效≈{eff} LUT级  (原始≈{d} ×2 跨沿)"
        else:
            head = f"=== #{i}  等效≈{eff} LUT级"
        edge = f"{le or '?'}▸{cap or '?'}"
        srctag = f"  起点 {launch}" if launch else ""
        print(f"\n{head}   终点 {nm}   [{edge}]{srctag}")
        steps = chain if a.full else chain[-16:]
        if not a.full and len(chain) > 16:
            print(f"      ... 前面还有 {len(chain)-16} 步")
        for k, label, loc, cum in steps:
            print(f"   {cum:>4}  {k:<7} {label[:56]:<56} {loc}")


if __name__ == '__main__':
    main()
