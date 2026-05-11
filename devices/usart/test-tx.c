#define out *(char*)0x10400
#define cfg *(char*)0x10401
void main()
{
  cfg = 0x1;
  const char* msg = "hello world\n";
  char* p = msg;
  while(1)
    if(*p)
      while(*p)
	out = *p++;
    else p = msg;
}
