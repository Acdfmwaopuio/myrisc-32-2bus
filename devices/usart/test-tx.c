#define uint8_t unsigned char
#define pch(ch) *set = ch 
void main()
{  
  uint8_t  *set = (uint8_t*)0x10400;
  pch('h');
  pch('e');
  pch('l');
  pch('l');
  pch('o');
}
