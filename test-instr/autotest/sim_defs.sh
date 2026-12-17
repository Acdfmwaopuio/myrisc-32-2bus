#!/usr/bin/env bash

# 已经并过了就直接返回（幂等）
if [ -n "${SIM_DEFS_APPLIED:-}" ]; then
   return 0 2>/dev/null || true
fi
SIM_DEFS_APPLIED=1

# 板级默认开关。用 `-`（而不是 `:-`）展开，所以**显式给空值也算数**：
#   BUS_PIPE_DEF=   -> 空 -> 不带 -D BUS_PIPE，也就是跑"不带片"的对照
BUS_PIPE_DEF="${BUS_PIPE_DEF--D BUS_PIPE}"

# 并进 EXTRA_DEFS：调用者已经给的额外开关保留。
# ⚠ 各 runner 用的是 `${EXTRA_DEFS:-}`（**空串也算"没给"**），所以这里
#   在 EXTRA_DEFS 为空时不要留下一个裸空格 —— 否则空值会被当成"给了"。
if [ -n "$BUS_PIPE_DEF" ] && [ -n "${EXTRA_DEFS:-}" ]; then
   EXTRA_DEFS="$EXTRA_DEFS $BUS_PIPE_DEF"
elif [ -n "$BUS_PIPE_DEF" ]; then
   EXTRA_DEFS="$BUS_PIPE_DEF"
fi
