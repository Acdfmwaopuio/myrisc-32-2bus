#define out *(char*)0x10400
#define cfg *(char*)0x10401
void main()
{
  cfg = 1;
  const char* msg = "hello world\n";
  char* p = msg;
  while(*p)
    out = *p++;
}
