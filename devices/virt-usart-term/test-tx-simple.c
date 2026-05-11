#define usart1_data *(char*)0x10400
#define usart1_cfg  *(char*)0x10401

void print(char* str)
{
  char* p = str;
  while(*p)
    usart1_data = *p++;
}

int scan(char* buffer)
{
  int len = 0;
  char* p = buffer;
  while(1)
    {
      char ch = usart1_data;
      if(ch)
	{
	  *p++ = ch;
	  len++;
	}
      else return len;
    }
}

void main()
{
  usart1_cfg = 0;
  const char* msg = "hello world\n";
  while(1)
    {
      usart1_data = usart1_data;
    }
}
