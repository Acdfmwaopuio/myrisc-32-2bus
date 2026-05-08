#define out *(char*)0x10400
void main()
{
  const char* msg = "hello world";
  char* p = msg;
  while(*p) out = *p++;
}
