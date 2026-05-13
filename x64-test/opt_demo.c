/* 演示 volatile 如何影响 QBE 的内存优化 */

/* 场景 1：普通指针，同一地址写后读 → QB 会优化掉第二次内存访问 */
int normal_same_addr(void) {
    int x;
    int *p = &x;
    *p = 42;         /* storew 42, p */
    return *p;       /* loadw r, p  → QBE 优化：直接返回 42，不发 load */
}

/* 场景 2：volatile 指针，同一地址写后读 → barrier 阻断优化 */
volatile int *mmio = (volatile int *)0x1000;
int volatile_write_then_read(void) {
    *mmio = 42;      /* storew 42, mmio + barrier */
    return *mmio;    /* barrier + loadw r, mmio → 必须发 load */
}

/* 场景 3：volatile 读两次（如轮询状态寄存器） */
int volatile_poll_status(void) {
    int s;
    s = *mmio;       /* barrier + loadw */
    s = *mmio;       /* barrier + loadw → 两次必须都发 load */
    return s;
}

/* 场景 4：普通指针，不同地址 → alias 分析说 MayAlias，不优化 */
int normal_diff_addr(int *a, int *b) {
    *a = 1;          /* storew 1, a */
    return *b;       /* loadw r, b → a 和 b 可能指向同一地址，不能优化 */
}

/* 场景 5：普通指针，连续两次读同一地址且中间无写 */
int normal_two_reads(int *p) {
    int a = *p;
    int b = *p;      /* QBE：两次读同一地址，可能只做一次 load */
    return a + b;
}

int main(void) {
    return normal_same_addr() + volatile_write_then_read() + normal_diff_addr(0,0);
}
