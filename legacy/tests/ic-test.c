#include <stdint.h>
#define irqs_num 8
#define ic_base 0x00400000

typedef struct{
  uint32_t
    isr_glo_en,
    isr_en,
    isr_trig_type,
    irqs,
    intr_id,
    curr_isr_entry; //0x14
  uint32_t _rsv[2];
  //offset=0x20
  uint32_t irq_entries[irqs_num];
}ic_t; 

void main()
{
  ic_t ic = *(ic_t*)ic_base;
  ic.isr_glo_en = 1;
  ic.isr_en = 1;
}

void irq1_isr()
{
  return;
}
