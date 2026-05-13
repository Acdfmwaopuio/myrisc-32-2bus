#define usart1_data *(volatile char*)0x10400
#define usart1_cfg  *(volatile char*)0x10401

void print(char* str) {
    while(*str) usart1_data = *str++;
}

void main() {
    usart1_cfg = 0;
    unsigned int num = 114514;
    char *buf = (char*)0x800, *buf2 = (char*)0x850,
	 *p = buf, *p2 = buf2;
    while(num)
    {
	 *p++ = '0' + (num % 10);
	 num /= 10;
    }
    *p = 0;
    p--;
    while(*p)*p2++ = *p--;
    print(buf2);
    while(1);
}
