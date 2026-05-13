/* RISC-V MMIO 测试 */

/* 场景 1：volatile 读两次（轮询状态寄存器） */
volatile int *mmio = (volatile int *)0x10000000;

int volatile_poll_status(void) {
    int s;
    s = *mmio;
    s = *mmio;
    return s;
}

/* 场景 2：volatile 写后读 */
int volatile_write_then_read(void) {
    *mmio = 42;
    return *mmio;
}

/* 场景 3：非 volatile 对照 — 应被优化 */
int normal_same_addr(void) {
    int x;
    int *p = &x;
    *p = 42;
    return *p;
}

/* 场景 4：非 volatile，同一指针两次读 */
int normal_two_reads(int *p) {
    int a = *p;
    int b = *p;
    return a + b;
}
