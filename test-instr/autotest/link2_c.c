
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
