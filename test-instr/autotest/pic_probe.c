
#define ODR  (*(volatile unsigned int *)(-0x800))

int counter;
const char msg[] = "ABC";
int table[4] = { 1, 2, 3, 4 };

int main(void)
{
	counter += msg[0] + table[2];
	ODR = (unsigned)counter;
	return 0;
}
