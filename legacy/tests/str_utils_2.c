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

void strdel(char *buf)
{
     char *p = buf;
     while(*p)*p++ = 0;
}

void main()
{
     usart1_cfg = 0;
       
     char* buf = (char*)0x2000;
     stradd(buf, "hello ");
     print(buf);
     strdel(buf);
     stradd(buf, "world\n");
     print(buf);
     
     while(1);
}
