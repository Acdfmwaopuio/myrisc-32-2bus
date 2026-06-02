#define usart1_data *(volatile char*)0x10400
#define usart1_cfg  *(volatile char*)0x10401

#define uint32_t unsigned int

void print(char* str)
{
     char *p = str, t = 0;
     while(t = *p++) usart1_data = t;
}

uint32_t stradd(char* dest, char* src)
{
     char *p = dest, *t = src, temp;
     while(*p)p++;
     while(temp = *t++) *p++ = temp;
     *p = 0;
     return p - dest;//返回新的长度
}

/* void __sprintf(char* buf, char* fmt, uint32_t* args) */
/* { */
/*     char *p = buf, t; */
/*     int *ap = (int*)args; */

/*     while(1) */
/*     { */
/* 	 t = *fmt; */
/* 	 if(!t)break; */
/* 	 fmt++; */
/* 	 *p = t; */
/* 	 p++; */
/*     } */
/* } */

void __sprintf(char* buf, char* fmt, ...)
{
    __builtin_va_list ap;
    __builtin_va_start(ap, fmt);

    char *p = buf, t;

    while(t = *fmt++) {
        if(t == '%') {
            switch(t = *fmt++) {
            case '%':
                *p++ = '%';
                break;
            case 's':
                char *s = __builtin_va_arg(ap, char*);
                while(*s) *p++ = *s++;
                break;
            case 'd':
                int v = __builtin_va_arg(ap, int);
                // 转十进制写 p...
                break;
            }
        } else {
            *p++ = t;
        }
    }
    *p = 0;
    __builtin_va_end(ap);
}

void main()
{
     usart1_cfg = 0;
     char *buf = (char*) 0x2000;
     
     __sprintf(buf, "abcd%%", 0);
     stradd(buf, "\n");
     print(buf); 
}
