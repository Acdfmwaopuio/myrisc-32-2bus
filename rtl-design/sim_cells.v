//=============================================================================
// sim_cells.v -- 厂商原语的**仿真替身**
//
// 为什么需要这个文件
// ------------------
// 板级顶层（tops/dbg/pico_dbg_top.v）例化了 Gowin 的 BUFG，把二分频出来的
// 派生时钟推上全局时钟网（不过全局缓冲会有 ~0.85ns 跨列偏斜，打穿 rst_cnt
// 的 hold 检查 —— 见那个文件里的详细说明）。
//
//   * 综合：BUFG 由 yosys 的 Gowin 原语库提供（synth_gowin -family gw2a 会读
//     +gowin/cells_xtra_gw2a.v），`make synth` / `make bit` 一切正常，而且
//     BUFG 会作为真实原语留在网表里给 nextpnr 摆到全局时钟脊上。
//   * 仿真：iverilog **没有**那个原语库，`make check` 会报
//     "Unknown module type: BUFG"。本文件补上替身。
//
// 为什么用 `__ICARUS__` 包着
// --------------------------
//   * iverilog **预定义** `__ICARUS__`（实测：vvp 能打出 "IS defined"）；
//   * yosys / synth_gowin **不定义**它（实测：read_verilog 后无未知模块报错）。
//
// 于是同一个文件可以**安全地同时进仿真和综合的源文件清单**（root Makefile 的
// board_srcs 就把它两边都带上了）：
//   仿真里替身生效，综合里本文件展开为空，不会和 Gowin 原语库里真正的 BUFG
//   撞成"重复定义"。
//
// 替身语义
// --------
// 纯连线：仿真里 O 就是 I，BUFG 不引入任何行为、不引入延迟。
// 仿真不需要建模全局时钟树的偏斜 —— 那个问题只存在于物理实现里。
//=============================================================================
`ifdef __ICARUS__

module BUFG (input I, output O);
   assign O = I;
endmodule

`endif
