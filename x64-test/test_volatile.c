/* Test: volatile MMIO-style accesses */
volatile int *mmio = (volatile int *)0x1000;

void mmio_write(int val) {
    *mmio = val;  /* volatile store → barrier after */
}

int mmio_read(void) {
    return *mmio; /* volatile load → barrier before */
}

int normal_add(int a, int b) {
    return a + b;  /* normal, no barrier */
}

int main(void) {
    int x = 42;
    int *p = &x;
    /* Non-volatile store should not have barrier */
    *p = 123;
    /* Non-volatile load should not have barrier */
    x = *p;
    return x;
}
