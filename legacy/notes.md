# 从源码挪出的长注释

> 本文件收集同目录源码里原有的多行注释，仅为存档；源码中已删除对应内容。

## `legacy/cpu_main.v`

### 原第 40–46 行

> 正常运行：isr_running = 0;intr = 0;
> 发生中断：isr_running = 0;intr = 1;
> 陷入中断：isr_running = 1;intr = 1;
> 当前ISR执行完毕：opcode = iret,isr_running = 1;
> 然后返回正常运行状态或者执行下一个ISR

