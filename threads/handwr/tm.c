#include "tm.h"

ctx *tcbs[task_cnt];
uint32_t cur_tid = 0;

void tm_init(void)
{
     INTR_IRQS                = IRQ_ALL_BITS;		//清上电残留
     INTR_ISR_VEC(IRQ_TIMER0) = (uint32_t)tm_sch_entry;	//irq0 的入口
     INTR_TRIG_TYPE           = 0u;			//电平触发
     INTR_ISR_EN              = IRQ_BIT(IRQ_TIMER0);	//放行定时器通道 0
     TIMER0_COUNT = 0u;		//EN 0->1 且 COUNT==0 时自动装载 LOAD
     TIMER0_LOAD  = TICK_CYCLES; //每20ms触发一次线程切换
     TIMER0_CTRL  = TIMER_EN | TIMER_PERIODIC | TIMER_IE; //启用定时器，按照周期工作，允许输出到irq
}

//调度线程算法在这里实现
static inline void set_next_tid(void)
{     
     //简单的完全平等的时间片轮转算法
     if(cur_tid < task_cnt - 1)cur_tid++;
     else cur_tid = 0;
}

//传入上一个线程的上下文指针,传出下一个线程的上下文指针
ctx *tm_sch_sw(ctx* past_ctx)
{
     past_ctx->pc = INTR_IRET_ADDR; //保存上一个线程的pc指针
     TIMER0_STATUS = TIMER_STATUS_EXPIRED;	//撤掉电平
     INTR_IRQS     = IRQ_BIT(IRQ_TIMER0);	//清挂起位

     //保存当前现场指针
     tcbs[cur_tid] = past_ctx;
     
     //调度线程算法调用
     set_next_tid();

     //设置恢复线程现场的指针
     INTR_IRET_ADDR = tcbs[cur_tid]->pc;
     return tcbs[cur_tid];
}

void tm_create_task(uint32_t tid, //线程id
		    void (*entry)(void), //线程入口
		    uint32_t stack_top) //线程栈顶
{
     ctx *f = (ctx*)(stack_top - sizeof(*f)); //创建一个指向线程栈顶的上下文指针
     uint32_t* w = (uint32_t*)f; //强制类型转化为uint32_t
     uint32_t k; 
     for(k = 0; k < ctx_words; k++) w[k] = 0; //清空指针f指向的那一块预留上下文的地方
     f->pc = (uint32_t*)entry;//设置其预留的初始pc为entry
     f->regs[1] = (uint32_t*)f;//设置其初始栈指针指向f
     tcbs[tid] = f;//把线程对应tid的槽位设为f
}
