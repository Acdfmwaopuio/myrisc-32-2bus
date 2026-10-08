#!/usr/bin/env python3
# rtl_path_depth.py —— **不综合**地找出 RTL 里最长的组合路径
#
# 用法
# ----
#   1) 先让 Verilator 把设计展开成 AST（只做 parse/elaborate/inline/优化，
#      **不综合、不映射工艺、不做时序分析**，整个 SoC 只要 0.13 秒）：
#
#        cd tops/dbg && make -n check     # 拿源码清单（或照抄 board_srcs）
#        verilator --lint-only --debug --dump-tree-json --top-module pico_dbg_top \
#            -DDBG -I../../rtl-design --Mdir /tmp/vt/obj <所有源文件...>
#
#      -> /tmp/vt/obj/Vpico_dbg_top_057_deadAllScoped.tree.json 是内联+死代码
#         消除之后、**调度之前**的扁平网表，最适合做结构分析。
#
#   2) 跑本脚本：
#
#        python3 scripts/rtl_path_depth.py \
#            --tree /tmp/vt/obj/Vpico_dbg_top_057_deadAllScoped.tree.json \
#            --meta /tmp/vt/obj/Vpico_dbg_top.tree.meta.json --topN 15 --full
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
# 与综合结果的交叉验证：tops/dbg/build/pnr_uart_muldiv.log 里有一条 nextpnr 的
# 真临界路径（soc.cu.alu_res -> ram_win_adapter -> dma -> rf.regs mux -> ALU ->
# 乘法 product_low），本脚本对当前默认构建给出的头名同样穿过
# CPU 总线 mux → ALU → 调试状态口 → DM，方向一致。

"""
rtl_path_depth.py --- 不综合，找 FPGA 设计里最长的组合路径。

输入是 Verilator 的 AST JSON dump（--debug --dump-tree-json 产出的某个 pass），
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
    def __init__(self, tree, meta=None):
        self.tree = tree
        self.index = {}
        self._build_index(tree)
        self.filemap = {}
        if meta:
            for k, v in (meta.get('files') or {}).items():
                self.filemap[k] = v.get('filename', v) if isinstance(v, dict) else v

        self.cdepth = {}              # 组合深度（solve 前为空）
        self.arr_depth = {}           # 数组元素深度
        self.cond_delay = {}          # var -> [(cond_delay, rhs_node)]
        self.arr_delay = {}           # array var -> [(cond_delay, rhs_node)]
        self.seq_vars = set()         # 时序赋值的输出（路径起点/终点）
        self.seq_endpoints = []       # (lhs_var, rhs_node, is_seq)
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
            self._walk_stmts(a.get("stmtsp") or [], ck, [], 0)

    def _active_is_clocked(self, active):
        st = self.one(active.get('sentreep'))
        if not st:
            return False
        for item in self.kids(st, 'sensesp'):
            if item.get('edgeType') not in (None, 'COMBO'):
                return True
        return False

    def _unwrap(self, x):
        """把 begin/end 包一层的东西摊开成语句列表。"""
        if not isinstance(x, list):
            return []
        while len(x) == 1 and isinstance(x[0], dict) and x[0].get('type') in ('BEGIN', 'NAMEDBLOCK'):
            x = x[0].get('stmtsp') or []
        return x

    def _walk_stmts(self, stmts, clocked, ctx, depth_stack):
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
                self._walk_stmts(s.get('stmtsp') or [], ck, ctx, depth_stack)
            elif t == 'ALWAYS':
                self._walk_stmts(s.get('stmtsp') or [], clocked, ctx, depth_stack)
            elif t in ('ASSIGN', 'ASSIGNDLY', 'ASSIGNW'):
                self._record(s, clocked, ctx)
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
                    self._walk_stmts(lk.get('thensp') or [], clocked, nctx, depth_stack + 1)
                self._walk_stmts(final_else, clocked, nctx, depth_stack + 1)
            elif t == 'CASE':
                conds = self.kids(s, 'exprp') + self.kids(s, 'condp')
                items = self.kids(s, 'itemsp')
                for it in items:
                    conds += self.kids(it, 'condsp')
                lvl = (s.get('loc'), conds, mux_levels(max(2, len(items) + 1)))
                nctx = ctx + [lvl]
                for it in items:
                    self._walk_stmts(it.get('stmtsp') or [], clocked, nctx, depth_stack + 1)
            elif t in ('BEGIN', 'NAMEDBLOCK', 'GENBLOCK', 'SCOPE', 'VARSCOPE',
                       'LOOP', 'WHILE'):
                self._walk_stmts(s.get('stmtsp') or [], clocked, ctx, depth_stack)
            else:
                sub = s.get('stmtsp')
                if isinstance(sub, list):
                    self._walk_stmts(sub, clocked, ctx, depth_stack)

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

    def _record(self, stmt, clocked, ctx):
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
        for nm in names:
            is_tmp = nm.startswith('__Vfunc_') or nm.startswith('__Vtask_')
            sequential = clocked and (stmt.get('type') == 'ASSIGNDLY' or not is_tmp)
            if sequential:
                self.seq_vars.add(nm)
                self.seq_endpoints.append((nm, rhs, True, stmt))
            else:
                terms, tail = self._ctx_terms(ctx)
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
        return max(cands, key=lambda x: x[0])

    def explain(self, n, stack=None, memo=None, ign=None):
        """返回 (深度, 链路)。链路元素 = (类别, 名字, RTL位置, 累计深度)，
        累计深度就是为了让"链路上每一步"和"报出来的总深度"对得上。"""
        if memo is None:
            memo = {}
        if stack is None:
            stack = set()
        if not isinstance(n, dict):
            return 0, ()
        key = (id(n), ign)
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
                if b > base:
                    base, chain = b, c
            for i in self.kids(n, 'bitp', 'lsbp'):
                b, c = sub(i)
                if b > base:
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

    def explain_var(self, name, stack, memo, ign=None):
        if name in stack or name == ign:
            return 0, ()
        drv = self.cond_delay.get(name)
        if not drv:
            return 0, (self._mk('src', name, '', 0),)
        stack.add(name)
        best = (0, (self._mk('src', name, '', 0),))
        for terms, tail, rhs, d_ign in drv:
            b, c = self.explain(rhs, stack, memo, d_ign)
            b += tail
            for cond, sh in terms:
                vb, vc = self.explain(cond, stack, memo, d_ign)
                if vb + sh > b:
                    b, c = vb + sh, vc
            if b > best[0]:
                best = (b, c)
        stack.discard(name)
        return best

    def explain_arr(self, name, stack, memo, ign=None):
        key = 'ARR:' + name
        if key in stack:
            return 0, ()
        drv = self.arr_delay.get(name)
        if not drv:
            return 0, (self._mk('src', name + '[..]', '', 0),)
        stack.add(key)
        best = (0, (self._mk('src', name + '[..]', '', 0),))
        for terms, tail, rhs, d_ign in drv:
            b, c = self.explain(rhs, stack, memo, d_ign)
            b += tail
            for cond, sh in terms:
                vb, vc = self.explain(cond, stack, memo, d_ign)
                if vb + sh > b:
                    b, c = vb + sh, vc
            if b > best[0]:
                best = (b, c)
        stack.discard(key)
        return best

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
    def top_paths(self, topN=20, include_outputs=True):
        memo = {}
        rows = []
        for nm, rhs, _, stmt in self.seq_endpoints:
            d, chain = self.explain(rhs, set(), memo)
            rows.append((d, nm, chain, 'ff'))
        rows.sort(key=lambda x: -x[0])
        seen = set()
        out = []
        for r in rows:
            key = r[1]
            if key in seen:
                continue
            seen.add(key)
            out.append(r)
            if len(out) >= topN:
                break
        return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--tree', required=True)
    ap.add_argument('--meta')
    ap.add_argument('--topN', type=int, default=10)
    ap.add_argument('--full', action='store_true', help='打印完整链路')
    ap.add_argument('--verbose', action='store_true')
    a = ap.parse_args()
    tree = json.load(open(a.tree))
    meta = json.load(open(a.meta)) if a.meta else None
    an = Analyzer(tree, meta)
    if a.verbose:
        an.solve(verbose=True)
    print(f"# 组合赋值目标 {len(an.cond_delay)} 个变量 / 时序赋值终点 {len(an.seq_endpoints)} 条")
    for i, (d, nm, chain, kind) in enumerate(an.top_paths(a.topN), 1):
        print(f"\n=== #{i}  深度≈{d} LUT级   终点 {nm}  (起点见链路第一行)")
        steps = chain if a.full else chain[-16:]
        if not a.full and len(chain) > 16:
            print(f"      ... 前面还有 {len(chain)-16} 步")
        for k, label, loc, cum in steps:
            print(f"   {cum:>4}  {k:<7} {label[:56]:<56} {loc}")


if __name__ == '__main__':
    main()
