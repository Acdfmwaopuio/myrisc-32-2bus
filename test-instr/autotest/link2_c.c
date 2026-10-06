//=============================================================================
// link2_c.c -- 【跨目标文件链接】测试的 C 半边（配合 link2_asm.s）
//
//   bash test-instr/autotest/run_link2.sh        <- 用这个
//
// 这个测试盯的是工具链里一条**曾经完全不通**的路径：把 C 和手写汇编
// **分别汇编成两个 .mo**，再由 ld 链在一起。
//
// 为什么曾经不通
// --------------
//   qbe 的 myrisc32 后端给函数标签**不发 `.globl`**（见
//   myrisc32/emit.c 的 myrisc32_emitfn()）。而链接器的可见性规则是
//   "本 .o 的符号全可见，别人的**只认 global**"（ldcore.c 的 find_symbol）。
//   于是"C 里定义、汇编里引用"的函数，在汇编那个 .o 看来是未定义符号 ——
//   `ld` 直接报 `错误：xxx.mo:N 未定义符号 'c_callback'`。
//
//   对照：数据定义走 qbe 核心的通用 emitlnk()，那里**一直有**
//   `if (l->export) fprintf(f, ".globl ...")`（qbe-1.2/emit.c:55）。
//   只有函数这条自己手写的路径漏了。修法就是把同样的判断补上。
//
// 顺带修的：crt0 的 `_start` 也标成 `.globl`。因为 `ld -e` 查符号用的是
//   `find_symbol(..., self=0, ...)`，即"**0 号 .o** 的全部符号 + 其它 .o 的
//   global" —— 不标 global 的话，谁排第一会决定 -e 能不能找到入口。
//
// 双向都要跨 .mo（这是本测试的全部意义）
// -------------------------------------
//   main -> asm_helper   : 汇编定义、C 调用  -> 靠 link2_asm.s 里手写的 .globl
//   asm_helper -> c_callback : C 定义、汇编调用 -> 靠**本次修复**自动发的 .globl
//   只测一个方向是不够的：只测前者的话，把修复回退掉测试照样过。
//
// 期望结果（tb 按这些值判）：
//   mem[0x100] = 0x1111    main 跑到了
//   mem[0x101] = 0x1106    asm_helper(5) 的返回值
//   mem[0x102] = 6         汇编透传给 c_callback 的实参
//   mem[0x103] = 0x2222    全部做完
//=============================================================================

#define REG(a) (*(volatile unsigned *)(a))

// 被汇编调用。**必须是非 static**：只有非 static 函数 cproc 才会在 QBE IL 里
// 发 `export`（cproc/qbe.c: `if (global) puts("export")`），后端才会给它发
// .globl。写成 static 的话它会变成 local，跨 .mo 引用必然失败。
unsigned c_callback(unsigned x)
{
	REG(0x408u) = x;		// 让 tb 看到汇编传下来的实参
	return x + 0x100u;
}

// 定义在 link2_asm.s 里（那边手写了 .globl）
extern unsigned asm_helper(unsigned x);

int main(void)
{
	REG(0x400u) = 0x1111u;		// 标志：进了 main
	REG(0x404u) = asm_helper(5u);	// main -> 汇编 -> C -> 回来
	REG(0x40Cu) = 0x2222u;		// 结束标志
	for (;;) {
	}
}
