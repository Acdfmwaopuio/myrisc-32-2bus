/* MMIO 轮询模式 — RISC-V 目标测试 */
/* 这是 MMIO 最典型的场景：轮询状态寄存器直到就绪 */

volatile int *status_reg = (volatile int *)0x10001000;
volatile int *data_reg  = (volatile int *)0x10001004;

/* 场景 A：忙等待轮询 — 同变量连续两次 volatile 读 */
int poll_status(void) {
    int s;
    do {
        s = *status_reg;
        s = *status_reg;  /* 两次读，丢掉第一次 */
    } while (!s);
    return *data_reg;
}

/* 场景 B：中断服务例程风格 */
volatile int g_flag;
volatile int g_value;

void irq_handler(void) {
    int flag;
    flag = *status_reg;           /* 读状态寄存器 */
    *status_reg = 0;              /* 清状态 */
    if (flag & 1) {
        g_value = *data_reg;      /* 读数据 */
        g_flag = 1;
    }
}

/* 场景 C：无 volatile 对照 */
int plain_copy(int *src, int *dst) {
    *dst = *src;
    *dst = *src;  /* 第二次写应被优化掉 */
    return *dst;
}
