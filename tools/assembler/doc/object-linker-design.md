# 支持目标代码的汇编器设计

> 状态：O1–O5 已全部实现并验证（见 §8.0 验收结果、§10 进度表）
> 关联：`assembler-workflow.md`（现有流水线）、`agent/IMPLEMENTATION_PLAN.md` Phase 2（TCC 多 section）

## 0. 目标与范围

**目标**：源文件 → 可重定位目标文件 → 链接器 → 最终镜像。

```
a.s ──as -c──> a.mo ─┐
b.s ──as -c──> b.mo ─┼──ld──> out.hex / out.bin
c.s ──as -c──> c.mo ─┘
```

**本设计不做**：

| 不做 | 原因 |
|---|---|
| 静态库 `.a` / 归档 | 没有需求，加进来要处理成员索引 |
| 增量编译缓存 | 编译速度不是瓶颈 |
| 调试信息（行号表 / 符号类型） | 格式留有扩展位，等真需要再加 |
| GNU ld 那种 linker script 语言 | 过度设计，见 §6.1 |
| `.bss` 的运行时清零语义 | 词法器里根本没有 `TOK_BSS`，见 §9.5 |

**最高优先级的约束**：现有调用方式 `as -i x.s -o x.hex -f hex` 的产出必须**逐字节不变**。依赖它的地方有 `Makefile:104,130,135,236`、`tops/dbg/dbg_host.py:284`、`tools/assembler/test/test_runner.sh:10`、以及 `tools/cproc-qbe-cc` 的 C 工具链。

---

## 1. 现状盘点

| 位置 | 现状 | 为什么要改 |
|---|---|---|
| `parser.c:14-17` | `Symbol { char name[64]; uint32_t address; }` | 没有段/段内偏移/可见性。地址是"最终绝对地址"，这正是可重定位的反面 |
| `parser.c:11,19-22` | `MAX_SYMBOLS 1024` 定长数组 | 链接期符号表必然超 |
| `parser.c:28-45` | `symtab_add` 已有重复检查 | 保留；但跨文件要靠 ld 再做一次 |
| `parser.c:58-59` | `MAX_CODE_BYTES 65536` | 恰好 64KB，零余量 |
| `parser.c:61-76` | `Parser` 里 `pc` / `org_addr` / `current_section` 并存 | `org_addr` 与 `pc` 语义重叠；三段共用一条线性 pc |
| `parser.c:75` | `enum {SEC_TEXT, SEC_DATA, SEC_RODATA}` | **只是标记，不独立缓冲** |
| `parser.c:960-966` | 段切换只改枚举值 | 段不是真的 |
| `parser.c:1039,1051` | `malloc(8192 * sizeof(Token))`，`token_count < 8192` | 硬编码上限，多文件/大文件立刻爆 |
| `parser.c:541` | `imm = (int16_t)(label_addr - p->pc)` | **静默截断**，无溢出检查 |
| `parser.c:618` | `hi20 = (label_addr + 0x800) >> 12` | 正确，逻辑要搬进 ld |
| `parser.c:321-322` | `lo12` 符号扩展 | 正确，逻辑要搬进 ld |
| `parser.c:386` | `*imm = (int16_t)label_addr`（sw 用裸标签） | 与 lw 的 lo12 不一致，见 §4.3 |
| `parser.c:862` | `symtab_add(..., p->pc)` | 标签直接记绝对地址 |
| `parser.c:980-1000` | `output_hex` 稀疏 `@ADDR` 输出 | **已经是地址感知的，保留复用** |
| `main.c:13` | `-i` 只接受单个输入 | 要支持多输入 / 位置参数 |

**唯一的好消息**：`output_hex` 用 `byte_addrs[]` 逐字节记地址、只在实际不连续处插 `@ADDR`（`parser.c:991-996`），所以 `.org 0x80000000` 这种稀疏布局今天就不占内存。对象格式必须保住这个性质（§3.5）。

---

## 2. 顶层架构：不要维护两条路径

**本设计最重要的一个决定**：

> 现有的"单文件直接出 hex"路径，重新实现为 `as → 内存对象 → 内部 ld → hex`。

**为什么**：现有全部测试（`test-instr/*.asm`、`tops/dbg/prog/*.s`、`tools/assembler/test/*.asm`、cproc 流水线）从第一天起就在替我们测链接器。否则会得到一个只有新测试覆盖的 ld，而旧路径随时可能与它不一致。

**代价**：`ld` 的核心必须是能吃内存结构的函数（`ldcore_link(ObjFile **, int, LdOpts *, Image *)`），文件读写只是它外面薄薄一层壳。

```
.s 文件
  │  PP 预处理        （已有，不动）
  │  LEX 词法          （已有，只放宽 token 上限）
  │  PARSE 两趟        （改：pass2 不再算标签值，改发重定位）
  ▼
ObjFile（内存结构）
  │
  ├──(-c)──>  .mo 文件（JSON，见 §3）
  │
  │  LDCORE：段排布 + 符号解析 + 重定位
  ▼
Image（字节 + 地址对）
  │
  ├──> .hex（output_hex，复用）
  └──> .bin（fwrite）
```

新文件：

```
src/object.h          段/符号/重定位/镜像的数据结构，汇编器与链接器的唯一接口 ✅ O3
src/object.c          符号表与内存回收                                      ✅ O3
src/ldcore.c          链接核心：段排布、符号解析、重定位回填、拼镜像        ✅ O3
src/object_json.c     .mo 读写（schema 专用解析器 + 严格 JSON 写出）        O4
src/ldmain.c          bin/myrisc32-none-abi-ld 的 CLI                       O4
```

`parser.c` 的 `parser_file()` 拆成两半：`compile_file()`（出 `ObjFile`）+ 一个薄壳（`-c` 写文件，否则直接进 `ldcore_link`）。
O3 已完成后半：`parser_file()` 现在是 `pass1 → pass2 → ldcore_link → output`。

---

## 3. 目标文件格式 `.mo`

### 3.1 决策

**JSON 语法，宽松读 / 严格写。**

- **宽松读**：接受 `//` 与 `/* */` 注释、`0x` 数字字面量、尾逗号、无引号键、单引号字符串。目的是让**手写**的 `.mo` 舒服。
- **严格写**：汇编器只输出严格 JSON —— 无注释、无尾逗号、键加引号、地址一律写成 `"0x.."` 字符串。目的是让机器生成的 `.mo` **能被 `json.loads` 直接读**，Python 侧工具免费可用（仓库里已有 9 个 Python 文件）。

这个组合两端都占：`python -c "import json,sys; json.load(open('a.mo'))"` 可用，同时手写也不必和引号逗号搏斗。

**扩展名用 `.mo`（MyRisc Object）而不是 `.o`**：树里已有大量 GCC 目标文件（`tools/assembler/build/*.o`、`tools/cproc-qbe-cc/**/*.o`），任何跨目录的 `*.o` 通配或 `find -name '*.o'` 都可能把它们和我们的目标文件混起来。改一个常量即可切回 `.o`。

**被否掉的方案**：

| 方案 | 否决理由 |
|---|---|
| 流式格式（`偏移: 字节... $label`） | 位置式，无自描述，扩展要靠发明新语法。省约 140 行 C 代码，但丢掉 Python 兼容和顺序无关性 |
| 严格 JSON 手写通用解析器 | 要处理全部 JSON5/JSON 产生式（浮点、全部转义、通用嵌套），约 300 行，报错只能给 "unexpected token" |
| vendor `jsmn` | jsmn 是通用 tokenizer，只吃严格 JSON。而我们是 schema 专用，自己写更短、报错更好、还不用引第三方（本仓库目前零外部依赖） |

### 3.2 完整格式

```json
{
  "magic": "MYR32O",
  "version": 1,
  "file": "a.s",

  "sections": [
    {
      "name": ".text",
      "align": 4,

      "bytes": [
        { "at": "0x00", "hex": "22500000 05050000 01550000 01000000" },
        { "at": "0x28", "hex": "01000000" }
      ],

      "labels": {
        "_start": "0x00",
        "loop":   "0x0c"
      },

      "global": [ "dly" ],

      "relocs": [
        [ "PCREL16", "0x00", "dly", "0", 5 ],
        [ "HI20",    "0x04", "msg", "0", 6 ],
        [ "LO12",    "0x08", "msg", "0", 7 ]
      ]
    }
  ]
}
```

| 字段 | 必填 | 类型 | 说明 |
|---|---|---|---|
| `magic` | ✓ | 字符串 | 固定 `"MYR32O"`，用来尽早发现"这不是目标文件" |
| `version` | ✓ | 整数 | 当前 `1`。不匹配直接报错，不做兼容猜测 |
| `file` | ✓ | 字符串 | 源文件名，**只为报错**：`a.s:12: 未定义符号 'foo'` |
| `sections` | ✓ | 数组 | 可为空数组 |
| `name` | ✓ | 字符串 | `.text` / `.rodata` / `.data` |
| `align` | | 整数 | 默认 4。小于 1 视作 1 |
| `bytes` | | 数组 | 字节碎片，见 §3.4 |
| `labels` | | 对象 | 名字 → 段内偏移 |
| `global` | | 数组 | 名字列表，必须在 `labels` 里出现过 |
| `relocs` | | 数组 | 重定位元组，见 §4 |

### 3.3 语法规则（一次定死）

1. **空白永不表达语义。** 缩进纯粹给人看，解析结果不得依赖它。
2. **逗号是装饰。** 可写可不写，永不要求、也永不禁止。这样"最后一个元素要不要加逗号"根本不存在。
3. **数字没有浮点。** `.mo` 里全是整数（版本、对齐、行号）。数字词法器只需整数，省掉小数点/指数/精度一整套。
4. **字符串转义只支持 `\"` `\'` `\\` `\n` `\t`**。其余一律报"不支持的转义"——比实现它们更安全。`\n` 是给字节 hex 串折行用的：折行必须是转义换行，裸控制字符会让 `json.loads` 直接报错，而转义后的 `\n` 在 hex 解析时被当空白跳过。
5. **`+0` 不合法。** 宽松读也不接受 `+` 前缀（JSON5 就不接受）。addend 写成 `"0"` 或 `"-4"`。
6. **键名不重复。** 同一个 section 里出现两个 `"bytes"` 是错误，不是追加。

### 3.4 数值约定

| 出现位置 | 写法 | 例子 |
|---|---|---|
| `at`、`labels` 的值 | `"0x.."` 十六进制**字符串** | `"0x1918"` |
| `align`、`version`、`line` | 十进制**数字** | `4` |
| addend | 十进制**字符串**（可负） | `"0"`、`"-4"` |

**为什么地址用字符串而不是数字**：严格 JSON 不允许 `0x` 字面量。写十进制（`"at": 4660`）没法读；写字符串既严格合法又可读，代价只是 ld 侧多一个 10 行的 hex 解析函数。

**宽松读接受两种**：`"0x04"` 和裸的 `0x04` 都吃。写出端永远用字符串形式。

### 3.5 字节碎片与稀疏空洞

`bytes` 是**碎片数组**而不是一整块缓冲，因为 §1 提到的稀疏布局必须保住：`.org 0x80000000` 不能变成一次 2GB 分配。

```
"bytes": [
  { "at": "0x00",   "hex": "..." },
  { "at": "0x1918", "hex": "..." }
]
```

`.org N` 的效果就是"关掉当前碎片，在偏移 N 处开新碎片"。空洞不需要 `00` 填充，也不占文件体积。

### 3.6 为什么字节一定是 hex 字符串

若把字节写成数字数组 `[34, 80, 0, 0, ...]`，一个 64KB 镜像会变成 20 多万字符的十进制堆，且 diff 时完全不可读。hex 字符串（带空格）是 3 字符/字节，和流式格式一样紧凑。**只要字节是字符串，JSON 的体积惩罚就只剩元数据那一小块。**

---

## 4. 重定位

### 4.1 回填字段由指令自己的编码决定，不由重定位类型决定

这是本设计里最省事的一点：**ld 不需要"这个重定位该改哪几个 bit"的知识。**

回填时 ld 做的是：

1. 读 `bytes` 里偏移 `at` 处的**第 0 个字节** —— 它就是 opcode（`parser.c:877` `emit_byte(p, instr & 0xFF)` 保证）
2. 用 `opcode_to_format(opcode)`（`instruct_def.h:187`）查出 `FMT_I` / `FMT_SW`
3. 按该格式的位域回填

这正是 `ld` 必须用 C 写、并链接 `build/libmyrisc32asm.a` 的原因：**编码知识只有 `instruct_def.h` 一份**，不会在 ld 里复制一遍然后慢慢跑偏。

若 `at` 处的 opcode 不是合法指令，直接报错（v1 的所有重定位都指向指令，不存在指向数据字的重定位）。

### 4.2 四种类型

| 类型 | 源码形式 | 现状实现 | 公式 |
|---|---|---|---|
| `PCREL16` | `@label`：条件分支、`jal`/`jalr`、`lw/sw ... @label(...)`、`addi rd, rs1, @label` | `parser.c:300`、`:362`、`:541` | `S + A − P` |
| `HI20` | `lui rd, label` | `parser.c:618` | `(S + A + 0x800) >> 12` |
| `LO12` | `addi rd, rs1, label`、`lw rd, label(rs1)` | `parser.c:321-322`、`:383-384` | `sext12((S + A) & 0xFFF)` |
| `LO16` | `sw rs2, label(rs1)` | `parser.c:386` | `(S + A) & 0xFFFF` |

其中 `S` = 符号最终绝对地址，`A` = addend，`P` = 被回填位置（即该段的链接期基址 + `at`）。

**v1 恒有 `A = 0`**：现有汇编器不支持 `label + N` 这种操作数（`parse_offset` 和 `handle_sem_branch` 都没有加法分支）。addend 字段现在就放进格式，是为了以后加 `sw a0, msg+4(...)` 时不用改格式版本号。

**`LO16` 是一个已知缺陷，v1 必须原样保留。** `lw rd, label(rs1)` 走 lo12 + 符号扩展，而 `sw rs2, label(rs1)` 走 `(int16_t)label_addr` —— 同一个"裸标签当内存偏移"的写法，两者不一致。要"逐字节不变"就得先照抄。等 O5 之后可以单独修，那会改变使用这种写法的程序的字节，需要单独审查（当前活跃程序里没人用这个形式，见 §8.3）。

`PCREL16` 在两种编码格式里字段位置不同（分支是 SW 型 4/12 拆分，`jal` 是 I 型的 bits[31:16]），**但因为有 §4.1，ld 不需要知道这件事**。

### 4.3 溢出必须是硬错误

`parser.c:541` 现在是 `imm = (int16_t)(label_addr - p->pc)` —— 超范围静默截断，算出一个错地址然后跑飞。这与 `RAM_LIMIT` 那类"静默成功"是同一类坑，而且是链接期最容易踩的：

- `PCREL16` 要从 `.text` 跳到 `.data`，跨度必然超 ±32KB
- 多文件拼接后，原来在两个文件里的近距离跳转可能被推远

**规则**：`PCREL16` 的值必须落在 16 位有符号范围 `[-32768, 32767]`，否则 ld 报错并给出公式、S、P 三个数。`HI20` 检查 `(S+A+0x800)` 不越过 32 位。

### 4.4 `HI20` / `LO12` 必须配对

`lui rd, sym` + `addi rd, rd, sym` 是一对：`hi20` 里的 `+0x800` 就是为补偿 `addi` 的符号扩展（`parser.c:617-618` 的注释）。

**校验规则**：`LO12` 记录必须紧邻同符号的 `HI20`（偏移相差 4，同段），否则 ld 报错。不校验的话，一个被打断的配对会静默算出错地址 —— 又是同一类"静默成功"。

### 4.5 为什么 v1 对所有引用都发重定位

严格说，**同段内的 `PCREL16` 汇编期就能算**（`S − P` 与段基址无关，两边一起平移）。但 `HI20`/`LO12`/`LO16` 永远算不了（它们是绝对地址）。

v1 的选择是**一律发重定位，不做局部解析优化**：

- 单一代码路径，"同一份引用"不会有两个可能不一致的实现
- 溢出检查统一在 ld 里做，不会出现"汇编期查了、链接期没查"
- `.mo` 更大、链接期多算一次 —— 这个规模下无所谓

**行为变化**：`as -c` 单独跑**不再报"未定义标签"**（推迟到 ld）。这是标准工具链的行为，但要在 §8 里明确记一笔。

---

## 5. 汇编器改动

### 5.1 数据结构

```c
// object.h
typedef struct {
    char    *name;          // ".text"
    uint32_t align;         // 默认 4
    Frag    *frags; size_t nfrag;      // {uint32_t at; uint8_t *bytes; size_t len;}
    Sym     *syms;  size_t nsym;       // {char *name; uint32_t off; bool global;}
    Reloc   *relocs; size_t nreloc;    // {RelocType t; uint32_t at; char *sym;
                                       //  int32_t addend; uint32_t line;}
} ObjSection;

typedef struct {
    char *src_file;         // 用于报错
    ObjSection *secs; size_t nsec;
} ObjFile;
```

`Parser` 里的 `code_bytes/byte_addrs/byte_count` 换成"当前段的当前碎片"，`current_section` 从枚举标记变成真正的段索引。

### 5.2 `.org` 语义的拆分

现状 `parser.c:699-703`：`.org N` 同时设 `org_addr` 和 `pc`，因为只有一条线性 pc，所以 N 实际是**绝对地址**。

对象模式下 `.org N` 定义成 **"下一条内容位于本段偏移 N"**：

- 单文件路径下一个对象、段基址默认 0，所以偏移 == 绝对地址 —— **与今天完全一致**
- 多文件时每个 `.o` 里的 `.org 0` 是"从本段开头"，否则多个文件的 `.text` 必然在 0 处重叠

**唯一的语义差异**：旧路径把 `.text` 和 `.data` 放在同一条线性 pc 上（`.data` 接在代码后面继续计数），对象模式下每个段从 0 独立计数。见 §8.3，实际影响只有一个不被构建的测试文件。

### 5.3 符号可见性

- 新增 `.globl name` 伪指令（`.global` 也认），词法器加 `TOK_GLOBL`
- 新增 `.local name`，用来撤销同一文件里前面的 `.globl`
- **默认局部**：只有标了 `.globl` 的名字才跨 `.o` 可见
- 局部符号只在定义它的 `.o` 内可见；本 `.o` 的符号优先于别的 `.o` 的全局同名符号
- 链接期两个 `.o` 的**全局**同名 → **报错**（不是静默先定义者胜）
- 标记先收集、pass1 走完再施加，所以 `.globl foo` 可以写在 `foo:` 之前

> **与初稿的差异**：初稿选的是"默认全部全局"，理由是"现有程序一行都不用改"。
> 实现时改成了默认局部，因为：现有程序全是单文件，默认局部同样一行都不用改
> （单文件里所有符号在本 `.o` 内都可见）；而多文件时默认全局意味着两个文件
> 不能各有 `loop` / `done` 这种极常见的局部名，拆文件会处处撞名。默认局部
> 也是所有真实汇编器的做法。
>
> 实测：两个文件各带自己的 `loop` 可正常链接；两个都写 `.globl loop` 才报重复。

### 5.4 修掉硬编码上限

| 位置 | 改法 |
|---|---|
| `parser.c:1039,1051` | token 数组改 `realloc` 倍增，去掉 8192 |
| `parser.c:11,19-22` | `SymbolTable` 改动态，去掉 `MAX_SYMBOLS` |
| `parser.c:58-59` | 字节缓冲改动态，去掉 `MAX_CODE_BYTES` |

这三条是 O1，纯内部重构，产出不变。

---

## 6. 链接器

### 6.1 段排布规则

**不做 linker script。** 规则简单到能背下来：

| 规则 | 内容 |
|---|---|
| 段间顺序 | 固定 `.text` → `.rodata` → `.data`，各按自己的 `align`（默认 4）对齐 |
| 段内顺序 | **命令行给的 `.mo` 顺序**。`ld a.mo b.mo` 与 `ld b.mo a.mo` 布局不同 —— 这就是"指定顺序"的全部语义 |
| 基址 | `.text` 默认 0；`--text-base` / `--rodata-base` / `--data-base` 可改 |
| 段内累积 | **每个 `.o` 的段整体平移**：`base = cursor − 段内最小偏移`（最小偏移 ≥ cursor 时取 0），然后 `cursor = base + 段范围`（段范围 = pass1 量出的 `size` 与最后一个字节末端中较大者） |

这条规则在实现时改过一次，值得记下原因。原稿写的是逐碎片 `start = max(cursor, at)`，它会把 `.o` 内部的空洞折叠掉：`.o` 里 `.org 0` 与 `.org 0x20` 两块，只要 `cursor > 0x20`，第二块就会被挪到第一块后面，"段内偏移"不再是"基址 + 偏移"。整体平移则保留了 `.o` 内部的相对布局，而且**每段仍只有一个基址** —— 于是符号地址 `base + offset`、回填位置 `P = base + 段内偏移` 都能统一算，不必逐碎片记账。

两种模型在**单 `.o`** 下完全相同（`cursor` 从 0 起、段内最小偏移也是 0 ⇒ `base = 0`），所以判据 (a) 不受影响。多 `.o` 时整体平移也就是"输入段刚性拼接"，与真实链接器一致。

"把若干 `.o` 依次拼起来"与"把源文件依次拼起来走旧路径"在**第二个源文件不含 `.org`** 时结果完全一致（§8.2）。

### 6.2 符号解析

1. 收集所有 `.o` 的所有 `global` 符号，得到 `名字 → (段, 段内偏移)`；**同名全局 → 错误**
2. 段排布完成后，把段内偏移加上段基址，得到 `名字 → 绝对地址`
3. 未定义的符号（出现在 `relocs` 里但没被任何 `global` 定义）→ **错误**，逐条报出 `文件:行号`
4. 若一个符号在多个 `.o` 里都是 `local` 且同名 —— 不冲突，各自独立（`labels` 是 per-object 的）

### 6.3 重定位执行

按 §4.1：读 opcode → `opcode_to_format()` → 回填。`LO12` 顺带做 §4.4 的配对校验。

### 6.4 入口点

`-e SYM`，默认 `_start`。

**并且要校验入口是 0。** 因为复位向量是硬连线的：`pcptr.v:35` `if(rst) data = 0;`，PC 只在跳转时才被改写。所以当前硬件**只能从地址 0 启动**。ld 若发现 `-e` 解析出的地址不是 0，应当报错而不是默默生成一个跑不起来的镜像。等以后 bootcode 有了加载器，这条校验自然放开。

### 6.5 输出

`.hex` 直接复用 `output_hex`（把它的输入从"扁平字节+地址数组"换成 `Image`）。`.bin` 保持 `fwrite`。

---

## 7. CLI

**`as` 二进制名和 `-i` 必须保持**（4 处在引用），新增 `-c` 与位置参数：

```bash
# 现有调用，产出逐字节不变
myrisc32-none-abi-as -i x.s -o x.hex -f hex

# 新增：只编译成目标文件
myrisc32-none-abi-as -c -i a.s -o a.mo
myrisc32-none-abi-as -c a.s -o a.mo          # 位置参数也接受

# 新增：多输入一次链接（等价于先 -c 再 ld）
myrisc32-none-abi-as -i a.s -i b.s -o out.hex -f hex
```

```bash
myrisc32-none-abi-ld [选项] file.mo...
  -o FILE            输出文件
  -f hex|bin         默认 hex
  -e SYM             入口符号，默认 _start
  --text-base N      段基址（同理 --rodata-base / --data-base）
  --map              打印段布局与符号表（多文件调试用）
  -h
```

`--map` 的输出建议（多文件链接失败时最有用）：

```
段布局:
  .text   0x00000000 - 0x0000003C  (60 B)  a.mo b.mo
  .rodata 0x0000003C - 0x00000048  (12 B)  a.mo
符号:
  _start  0x00000000  GLOBAL  a.mo
  dly     0x00000028  GLOBAL  b.mo
  loop    0x0000000C  LOCAL   a.mo
```

报错风格沿用 `tools/assembler_v2` 那套（`input.asm:10:5: Error: ...`）：

```
b.mo:3: Error: 未定义符号 'dly'
a.mo:6: Error: PCREL16 溢出: S=0x00001234 P=0x00000004 → -4668 (允许 [-32768, 32767])
```

---

## 8. 兼容性与验收判据

### 8.0 验收结果（O1–O5 完成时）

| 判据 | 内容 | 结果 |
|---|---|---|
| **(a)** | `as -i x.s -o x.hex -f hex` 产出逐字节不变 | ✅ 23/23（基线存于 `/tmp/base/`，md5 对照） |
| **(a')** | `as -c x.s -o x.mo` 后 `ld` 回来，与直出逐字节相同 | ✅ 23/23 |
| **(b)** | 多文件链接 == 拼接源文件 | ✅ `blink_half.s` 拆成 `blink_main.s` + `delay.s`（后者加 `.globl dly`），结果与拼接源走旧路径逐字节相同，也等于原完整程序 |
| **(c)** | 重定位溢出是硬错误 | ✅ `PCREL16` 超 ±32KB 报错并给出 S/P/差值；旧版 `(int16_t)` 静默截断成 0，`beq` 跳回自身 |

回归套件：`tools/assembler/test/test_runner.sh` 65/65；`-Wall -Wextra` 无警告。

### 8.1 判据 (a)：旧路径逐字节不变

对现有全部测试程序，`as -i x.s -o x.hex -f hex` 的产出与改动前**逐字节相同**。

**动手前必须先存基线**，否则改完没有对照物：

```bash
# O1 之前先跑一次，把基线落到 tmpfs（模拟产物按惯例不进仓库）
for f in <全部现有 .s/.asm>; do
    tools/assembler/bin/myrisc32-none-abi-as -i "$f" -o /tmp/base/$(basename $f).hex -f hex
done
```

覆盖范围至少包括：`tools/assembler/test/*.asm`、`test-instr/*.asm`、`tops/dbg/prog/*.s`、`tops/blinky/*.s`。

### 8.2 判据 (b)：多文件链接等于拼接源文件

```bash
as -c a.s -o a.mo && as -c b.s -o b.mo
myrisc32-none-abi-ld a.mo b.mo -o out.hex

# 对照：把 a.s 与 b.s 内容依次拼接成 ab.s，用旧路径
as -i ab.s -o ab.hex -f hex
diff out.hex ab.hex        # 期望无差异
```

**这个判据成立的严格条件**：`b.s` 里**不含 `.org`**。因为 §5.2 把 `.org` 的语义改成了段内偏移 —— 拼接后 `b.s` 的 `.org 0` 会跳回 0，而对象模式下它是"从 b 的段开头"。所以对照用例要选"只有第一个文件有 `.org 0x00`"的切法（例如把 `tops/dbg/prog/blink_half.s` 的延时子程序拆成第二个文件）。

### 8.3 已知的兼容性例外

| 例外 | 影响 | 处置 |
|---|---|---|
| 段被真正分开 | 唯一在 `.text`/`.data` 之间来回切的文件是 `tools/cproc-qbe-cc/cproc/test-prtf-simple.s`（`:1,9,32` 是 `.text`，`:121-154` 是 `.data`，`:160` 又是 `.text`）。旧行为把 `.data` 内联在代码流里，新行为会把它移到 `.data` 段 | 该文件**不被任何构建目标引用**（已确认），是残留测试件。归档为"布局修正"，不追求逐字节一致 |
| `LO16` vs `LO12` | §4.2 的不一致原样保留 | 当前活跃程序里没有 `sw rs2, label(rs1)` 这种裸标签写法（已确认）。O5 之后可单独修，需单独审查 |
| `as -c` 不报未定义符号 | 诊断推迟到 ld | 标准行为。`as`（不带 `-c`）和 `ld` 都会报，用户可见行为保留 |

### 8.4 判据 (c)：溢出是硬错误

构造一个 PCREL16 超范围的用例（`.text` 跳到远处的 `.data`），确认 ld 报错而不是静默截断。

---

## 9. 已知风险与坑

1. **`sw` 的 `LO16` 与 `lw` 的 `LO12` 不一致**（§4.2）—— 照抄，不"顺手修"，否则字节会变。
2. **`.org` 语义拆分**（§5.2）—— 不拆则多文件必然重叠；拆了则拼接对照用例要选对（§8.2）。
3. **`HI20`/`LO12` 配对**（§4.4）—— 不校验就是静默错地址。
4. **静默截断改硬错误**（§4.3）—— 会**暴露出**现在被静默截断的程序。O4 落地前要先跑一遍看有多少，避免"改完才发现一堆程序本来就跑得不对"。
5. **未定义符号推迟到 ld**（§4.5）—— `as -c` 单独跑不再报。
6. **二进制名与 `-i` 不能动**（§7）—— 4 处引用。
7. **入口必须是 0**（§6.4）—— 硬件复位向量硬连线，ld 要校验。
8. **段属性里的 `base`** —— 格式里预留可选 `base` 字段，v1 只需 `.text` 默认 0 就能覆盖全部现有程序。
9. **`.bss`** —— 词法器没有 `TOK_BSS`，本设计不引入。
10. **不涉及微码** —— 本次改动全在软件侧，`data/mcode_init.hex` 不受影响。

---

## 10. 实施阶段

每一步单独可验证、单独可提交。

| 步 | 内容 | 改动文件 | 验收 | 状态 |
|---|---|---|---|---|
| **O1** | 动态化：token 数组、符号表、字节缓冲去上限 | `parser.c` | 判据 (a) 全绿（纯内部重构） | ✅ `b2b7488` |
| **O2** | 引入真段：每段独立碎片缓冲、段切换真的换缓冲、`.org` 读写段内偏移 | `parser.c` | 判据 (a) 全绿 | ✅ `7cbaee8` |
| **O3** | 引入对象结构 + 内部链接：pass2 改发重定位，旧路径 = `compile → 内存对象 → ldcore_link → hex` | `parser.c`、新增 `object.h`/`object.c`、`ldcore.c` | **判据 (a) 全绿 —— 最关键的一步** | ✅ `479f335` |
| **O4** | 文件化 + 独立 ld：`.mo` 读写、`-c`、`bin/myrisc32-none-abi-ld`、段序、`-e`、溢出硬错误 | 新增 `object_json.c`、`ldmain.c`、`Makefile`、`main.c` | 判据 (b)、(c) | ✅ `bca56ad` |
| **O5** | 基址选项、`--map`、`.globl`/`.local` 可见性、`base` 字段 | `lexer.c/h`、`parser.c`、`object.h`、`object_json.c`、`ldcore.c`、`ldmain.c` | `test-instr/*.asm` 全部通过 | ✅ `9173a78` |

**O1–O5 全部完成。** 三条验收判据的最终状态见 §8。

### 实施中发现并顺带修掉的问题

| 问题 | 位置 | 修于 |
|---|---|---|
| `emit_byte` 完全不查边界，超过固定 64KB 缓冲就静默越界写堆（实测旧二进制在 131071 字节的程序上段错误） | `parser.c` `emit_byte` | O1 |
| 符号表 `strncpy` 未封口，源串不短于 63 字符时目标可能无终止符 | `parser.c` `symtab_add` | O1 |
| token 数硬上限 8192，超出静默截断 token 流 | `parser.c` `parser_file` | O1 |
| pass1 与 pass2 都登记 `.label`，第二次必然撞名（实测打印"重复定义"但退出码仍为 0；无人使用故未暴露） | `parser.c` pass2 | O2 |
| `.text`/`.rodata`/`.data` 只是枚举标记，三段共用一条线性 pc；`.data` 内联在代码流里 | `parser.c` | O2 |
| `PCREL16` 超范围时 `(int16_t)` 静默截断，算出错地址然后跑飞（实测 `beq` 跳回自身而不是 0x10000） | `parser.c` → `ldcore.c` | O3 |
| **入口校验是死代码**：`ldcore_check_entry` 在 `ldcore_link` 之前调用，但符号的 `address` 要到链接里的 `symtab_resolve` 才填（`symtab_add` 里恒置 0）。于是 `(addr != 0)` 永远不成立，`--text-base` 把 `_start` 推离 0 时照旧静默通过 —— 恰好漏掉它唯一要拦的情况（实测 `--text-base 0x100` 时符号表打印 `_start 0x0100` 却退出码 0，镜像从 `@00000100` 起，而复位向量硬连线到 0） | `ldmain.c` 调用顺序 | O5 后复查 |
| 反汇编完成提示的条件写反：给了 `-o` 反而打印"(输出至 stdout)" | `main.c` | O5 后复查 |

### 实现中定下的、必须在 O4 记住的一条

`Reloc` 在**内存里**存的是**字节下标**（`s->bytes[]` 的下标），不是段内偏移。
两者因为 `.org` 造成的地址空洞而不相等 —— `tools/assembler/test/test_verilog.asm`
里 `.org 0x1000` 之后第 4 条指令的段内偏移是 `0x100C`，字节下标却只有 12。
回填要的是下标，段内偏移由 `addrs[bidx]` 得到。

**O4 写 `.mo` 时要把下标换算成段内偏移**（格式里 `relocs` 的第二个元素是偏移，
见 §3.2）；读回来时反向换算。搞反了会读到别的指令，或者误报"超出段范围"。


**O3 是风险集中的一步**：它同时改动"标签值怎么算"和"字节最终怎么落地"。所以 O1、O2 先把上限和段的架子搭好、且各自保持产出不变，O3 才有可能一次对齐。

---

## 11. 附录 A：一个完整的 `.mo`

下面这段对应的源是（`a0 = r5`，`zero = r0`；字节由 `encode_sw_type`/`encode_i_type`/`handle_sem_lui` 推导）：

```asm
        bneq a0, zero, dly      @0x00
        lui  a0, msg            @0x04
        addi a0, a0, msg        @0x08
        nop                     @0x0c
```

`as -c a.s -o a.mo` 产出：

```json
{
  "magic": "MYR32O",
  "version": 1,
  "file": "a.s",
  "sections": [
    {
      "name": ".text",
      "align": 4,
      "bytes": [
        { "at": "0x00", "hex": "22500000 05050000 01550000 01000000" }
      ],
      "labels": { "_start": "0x00" },
      "global": [],
      "relocs": [
        [ "PCREL16", "0x00", "dly", "0", 1 ],
        [ "HI20",    "0x04", "msg", "0", 2 ],
        [ "LO12",    "0x08", "msg", "0", 3 ]
      ]
    }
  ]
}
```

注意三个立即数位置都是 `00` —— 这正是"还没定稿"的表现。

再配上 `b.mo`（`dly` 在 `.text` 偏移 0，`msg` 在 `.rodata` 偏移 0）后 `ld a.mo b.mo`：设 `dly` 落在 0x10、`msg` 落在段排布后的 0x1234，则

| 记录 | 公式 | 值 | 字节变化 |
|---|---|---|---|
| `PCREL16` @0x00 | `0x10 + 0 − 0x00` | `0x0010` | `22 50 00 00` → `22 50 00 01` |
| `HI20` @0x04 | `(0x1234 + 0x800) >> 12` | `1` | `05 05 00 00` → `05 15 00 00` |
| `LO12` @0x08 | `sext12(0x1234 & 0xFFF)` | `0x234` | `01 55 00 00` → `01 55 34 02` |

## 12. 附录 B：端到端命令（真实文件）

```bash
# 0) 基线（O1 之前跑一次，存到 tmpfs）
tools/assembler/bin/myrisc32-none-abi-as -i tops/dbg/prog/blink_half.s \
    -o /tmp/base/blink_half.hex -f hex

# 1) 拆成两个目标文件（延时子程序挪到 delay.s，去掉其中的 .org）
tools/assembler/bin/myrisc32-none-abi-as -c -i tops/dbg/prog/blink_half.s -o /tmp/blink.mo
tools/assembler/bin/myrisc32-none-abi-as -c -i /tmp/delay.s               -o /tmp/delay.mo

# 2) 链接
tools/assembler/bin/myrisc32-none-abi-ld /tmp/blink.mo /tmp/delay.mo -o /tmp/link.hex --map

# 3) 对照拼接结果
tools/assembler/bin/myrisc32-none-abi-as -i /tmp/blink_half_joined.s -o /tmp/joined.hex -f hex
diff /tmp/link.hex /tmp/joined.hex

# 4) 反汇编核对（现有能力）
tools/assembler/bin/myrisc32-none-abi-as -d /tmp/link.hex
```

## 13. 待定项

| 项 | 选项 | 默认取舍 |
|---|---|---|
| 扩展名 | `.mo` / `.o` | `.mo`（避免与 GCC 的 `*.o` 混淆） |
| 重定位类型命名 | `PCREL16/HI20/LO12/LO16` / `R_MYRISC32_*` | 前者。若 TCC 那条线（`agent/IMPLEMENTATION_PLAN.md` Phase 2）复活，加一层别名映射即可，不影响格式 |
| `.org` 是否保留绝对语义 | 否 / 加显式 `anchor` 指令 | 否（§5.2），现有程序靠"`.text` 基址默认 0"覆盖 |
