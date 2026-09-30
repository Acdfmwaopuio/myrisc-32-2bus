#!/usr/bin/env bash
#=============================================================================
# fast_build.sh -- 迭代用的快路：综合 + 布线 + 打包，**跳过 yosys 的 autoname**
#
#   cd tops/dbg && bash fast_build.sh              # 产物落 /tmp/myrisc-fast/dbg
#   OUT=/tmp/xx bash fast_build.sh                 # 换输出目录
#   ROUTER=router1 bash fast_build.sh              # 换布线器（对比用）
#   NOTIMING=1 bash fast_build.sh                  # 关掉时序驱动布局（更快）
#   FLASH=1 bash fast_build.sh                     # 打完包顺手烧 SRAM
#
# 和 `make bit` 有什么不一样
# -------------------------
#   只差**一件事**：跳过 yosys 的 `autoname`。
#   synth_gowin 的 map_cells 组是：
#       techmap -map +/gowin/cells_map.v
#       opt_lut_ins -tech gowin
#       hilomap -singleton -hicell VCC V -locell GND G
#       clean
#       autoname            <-- 只给网线起名字（方便看波形），但最慢
#   所以这里 `-run begin:map_cells` 停在它前面，再手工补上其余四条，
#   然后照旧 check + write_json。**网表结构不变**，只是线没名字。
#     ⚠ 代价：nextpnr 的时序报告、GUI、以及之后的波形里，网线名会变成
#       $auto$... 那种；要排时序问题/看波形时就老老实实跑 `make bit`。
#
#   实测（tops/blinky）：`make synth` 66 s，其中 autoname 47 s（72%）；
#   跳过之后 17 s。布线/打包那两段没动。
#
# 为什么不覆盖 make 的产物
# ------------------------
#   默认写到 /tmp/myrisc-fast/<板卡目录>/，和 make 的 /tmp/myrisc-build/ 分开，
#   两边可以同时存在、互不干扰。要烧哪一份由你自己选。
#
# 源文件清单怎么来的
# ------------------
#   从 `make -n synth` 的输出里**现取** `read_verilog -I ...` 那一串，
#   这样根 Makefile 的 rtl_srcs 改了这里自动跟上，不会静默漂移。
#   （老实的做法是把这个清单再抄一遍，然后等着它和 Makefile 不一致。）
#=============================================================================
set -eu

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
cd "$DIR"

TOP=${TOP:-pico_dbg_top}
CST=${CST:-dbg.cst}
DEVICE=${DEVICE:-GW2AR-LV18QN88C8/I7}
FAMILY=${FAMILY:-GW2A-18C}
OUT=${OUT:-/tmp/myrisc-fast/$(basename "$DIR")}

ROUTER=${ROUTER:-router2}		# nextpnr 默认是 router1
THREADS=${THREADS:-$(nproc)}
NOTIMING=${NOTIMING:-0}
FREQ=${FREQ:-12}			# 与本流程原来的隐含默认值一致（.cst 里没有 FREQUENCY）

# extra_flags 在板级 Makefile 里是 `-D DBG $(user_flags)`。
# ⚠ 这里没法从 Makefile 自动取（它在 -p 之前），改了 user_flags 记得也改这里。
EXTRA_FLAGS=${EXTRA_FLAGS:-"-D DBG"}

mkdir -p "$OUT"
# 计时用 bash 内建 time（这台机器上**没有** /usr/bin/time）
TIMEFORMAT='    >>> %R s'

# ---- 从 Makefile 现取源文件清单 -------------------------------------------
RV=$(make -s -n synth BUILD_DIR="$OUT" 2>/dev/null | tr '\n' ' ' \
     | grep -o 'read_verilog -I [^;]*' | head -1)
if [ -z "$RV" ]; then
    echo "!! 没能从 make -n synth 里取到 read_verilog 清单" >&2
    exit 1
fi

SYN="$OUT/${TOP}_syn.json"
PNR="$OUT/${TOP}_pnr.json"
BIT="$OUT/${TOP}.fs"

echo "== [1/3] yosys（跳过 autoname）-> $SYN =="
# shellcheck disable=SC2086
time yosys $EXTRA_FLAGS -D RAM_INIT -p \
  "$RV; \
   synth_gowin -family gw2a -top $TOP -run begin:map_cells; \
   techmap -map +/gowin/cells_map.v; \
   opt_lut_ins -tech gowin; \
   hilomap -singleton -hicell VCC V -locell GND G; \
   clean; \
   hierarchy -check; stat; check -noinit; blackbox =A:whitebox; \
   write_json $SYN"

echo "== [2/3] nextpnr（$ROUTER，$THREADS 线程$([ "$NOTIMING" = 1 ] && echo "，已关时序驱动")）-> $PNR =="
PNR_OPTS=()
[ "$NOTIMING" = 1 ] && PNR_OPTS+=(--no-tmdriv)
time nextpnr-himbaechel --json "$SYN" --write "$PNR" \
    --device "$DEVICE" \
    --vopt family="$FAMILY" \
    --vopt cst="$CST" \
    --freq "$FREQ" \
    --router "$ROUTER" --threads "$THREADS" "${PNR_OPTS[@]}" \
    --report "$OUT/${TOP}_report.json" 2>&1 | \
  grep -E "Info|Warning|Error|用时|PASS|FAIL|Max frequency" || true

echo "== [3/3] gowin_pack -> $BIT =="
time gowin_pack -d "$DEVICE" -o "$BIT" "$PNR"

echo
echo "产物：$BIT"
echo "  （make 的产物还在 /tmp/myrisc-build/$(basename "$DIR")/，没被动过）"
ls -la "$OUT"

if [ "${FLASH:-0}" = 1 ]; then
    echo "== 烧到 SRAM =="
    # shellcheck disable=SC1090
    source /home/share/appimages/oss-cad-suite/environment
    openFPGALoader -b tangnano20k "$BIT"
fi
