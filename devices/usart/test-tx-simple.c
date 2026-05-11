#define out *(char*)0x10400
#define cfg *(char*)0x10401
/* 不可用
void print(char* str)
{
  char* p = str;
  while(*p)
    out = *p++;
}
*/
void main()
{
  cfg = 1;
  const char* msg = "hello world\n";
  while(1)
    {
      char* p = msg;
      while(*p)
	out = *p++;
    }
}
