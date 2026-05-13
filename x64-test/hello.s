.data
.balign 1
.Lstring.2:
	.ascii "hello, cproc + qbe!\000"
/* end data */

.text
.globl main
main:
	pushq %rbp
	movq %rsp, %rbp
	leaq .Lstring.2(%rip), %rdi
	callq puts
	movl $0, %eax
	leave
	ret
.type main, @function
.size main, .-main
/* end function main */

.section .note.GNU-stack,"",@progbits
