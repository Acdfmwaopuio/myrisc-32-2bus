#!/usr/bin/env bash
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/sim_defs.sh"   # 仿真期宏默认（板级默认的 -D BUS_PIPE 在这里统一加上；见该文件头）
ROOT="$(cd "$DIR/../.." && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

CC_DIR="$ROOT/tools/cproc-qbe-cc"
CPROC="$CC_DIR/cproc/cproc"
QBE="$CC_DIR/qbe-1.2/qbe"
CRT0="$CC_DIR/qbe-1.2/myrisc32/crt0.s"
AS="$ROOT/tools/assembler/bin/myrisc32-none-abi-as"
RTL_DIR="$ROOT/rtl-design"

# 源码就是**上板用的那一份**，这里只多传两个 -D 把节奏缩短。
SRC="$ROOT/tops/dbg/prog/led_flow_c.c"
DLY_OUTER="${DLY_OUTER:-2}"		# 仿真里外层只跑 2 趟，够看出节奏

make -s -C "$CC_DIR/qbe-1.2" >/dev/null || {
  echo "!! qbe 构建失败，先跑 make -C tools/cproc-qbe-cc/qbe-1.2 看错误" >&2; exit 1; }
make -s -C "$ROOT/tools/assembler" >/dev/null || {
  echo "!! 汇编器构建失败，先跑 make -C tools/assembler 看错误" >&2; exit 1; }

# 编译仿真（一次就够，两次跑只是换镜像）
echo "== [1/4] 编译仿真 =="
. "$DIR/rtl_srcs.sh"          # RTL 源文件清单（唯一一份，见该文件头）
if ! TMPDIR="$BUILD" iverilog -g2012 -D test -D sim ${EXTRA_DEFS:-} -I "$RTL_DIR" \
        -s led_flow_tb -o "$BUILD/led_flow.vvp" \
        "$DIR/led_flow_tb.v" "${RTL_SRCS[@]}"; then
    echo "LED_FLOW RESULT: FAIL (compile error)"; exit 1
fi

# 跑一遍：DLY_INNER 由参数给定，**只在 stdout 上回一个驻留拍数**
#      （工具链与仿真的输出全走 stderr，否则会被 $() 一起抓走）
run_once () {
    local inner="$1"
    local tag="i$inner"

    echo "== [2/4] cproc/qbe/as : DLY_OUTER=$DLY_OUTER DLY_INNER=$inner ==" >&2
    "$CPROC" -emit-qbe -DDLY_OUTER="$DLY_OUTER" -DDLY_INNER="$inner" \
        "$SRC" -o "$BUILD/led_$tag.ssa" >&2 || return 1
    "$QBE" -o "$BUILD/led_$tag.asm" "$BUILD/led_$tag.ssa" >&2 || return 1
    # crt0（设栈顶 + 跳 main）是一份**普通汇编**，当第一个输入传进去。
    "$AS" -i "$CRT0" -i "$BUILD/led_$tag.asm" -o "$BUILD/led_$tag.hex" -f hex >&2 || return 1

    # 默认构建里乘除单元被裁掉（alu.v:62 的 USE_MULDIV），程序里一条乘除都不能有
    if grep -qE "^[[:space:]]*(mul|mulu|div|divu|rem|remu)[[:space:]]" \
            "$BUILD/led_$tag.asm"; then
        echo "  !! 生成的汇编里有乘除法，而默认构建裁掉了乘除单元" >&2
        grep -nE "^[[:space:]]*(mul|mulu|div|divu|rem|remu)[[:space:]]" \
            "$BUILD/led_$tag.asm" | head -3 >&2
        return 1
    fi

    python3 "$ROOT/tools/hex2words.py" "$BUILD/led_$tag.hex" \
        "$BUILD/led_$tag.words.hex" >&2

    TMPDIR="$BUILD" vvp "$BUILD/led_flow.vvp" "+hex=$BUILD/led_$tag.words.hex" \
        > "$BUILD/led_$tag.log" 2>&1
    cat "$BUILD/led_$tag.log" >&2

    grep -q "^LED_FLOW RESULT: PASS" "$BUILD/led_$tag.log" || return 1
    sed -n 's/^DWELL_CYCLES=//p' "$BUILD/led_$tag.log" | head -1
}

D200="$(run_once 200)" || { echo "LED_FLOW RESULT: FAIL (inner=200)"; exit 1; }
D400="$(run_once 400)" || { echo "LED_FLOW RESULT: FAIL (inner=400)"; exit 1; }

echo "== [3/4] 标定延时环 =="
#   dwell = DLY_OUTER * (A + DLY_INNER * C)
#   D400 - D200 = DLY_OUTER * 200 * C
if ! python3 - "$D200" "$D400" "$DLY_OUTER" <<'PY'
import sys
d200, d400, outer = int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3])
c = (d400 - d200) / (outer * 200.0)          # 内层每次迭代的拍数
a = d200 / outer - 200 * c                   # 外层每趟的固定开销
print("  内层每迭代 C = %.2f 拍  外层每趟固定开销 A = %.2f 拍  (%d×%d 拍/颗)"
      % (c, a, outer, d200))

# 板上默认参数（与 led_flow_c.c 里的缺省一致）
BOARD_OUTER, BOARD_INNER, FCLK = 14, 7000, 27e6
tot = BOARD_OUTER * (a + BOARD_INNER * c)
print("  板上 DLY_OUTER=%d DLY_INNER=%d @ %.0fMHz:" % (BOARD_OUTER, BOARD_INNER, FCLK/1e6))
print("    每颗灯驻留 = %.0f 拍 = %.3f 秒" % (tot, tot / FCLK))
print("    整圈 4 颗   = %.0f 拍 = %.3f 秒" % (4 * tot, 4 * tot / FCLK))
PY
then
    echo "LED_FLOW RESULT: FAIL (标定失败：dwell 不是数字？)"
    exit 1
fi

echo "== [4/4] 结论 =="
echo "==> EXIT 0 (PASS)"
exit 0
