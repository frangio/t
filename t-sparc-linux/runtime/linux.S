/*
 * Linux system calls on 32-bit SPARC. The kernel sets the carry flag on
 * failure, with errno in %o0. These are leaf routines: they trap in their
 * caller's register window.
 */
	.text
	.align	4

/* long linux_syscall(long n, long a, long b, long c, long d, long e) */
	.global	linux_syscall
	.type	linux_syscall, #function
linux_syscall:
	mov	%o0, %g1
	mov	%o1, %o0
	mov	%o2, %o1
	mov	%o3, %o2
	mov	%o4, %o3
	mov	%o5, %o4
	ta	0x10
	bcs,a	1f
	 sub	%g0, %o0, %o0		! -errno
1:	retl
	 nop
	.size	linux_syscall, . - linux_syscall

/*
 * read(2) and write(2), in the C convention. T waits for input in read, and
 * its signal handler takes a signal that arrives in one of its foreign
 * calls to have interrupted T's own register window, as it did with
 * SunOS's libc.
 */
	.global	read
	.type	read, #function
read:
	ba	1f
	 mov	3, %g1			! read
	.size	read, . - read

	.global	write
	.type	write, #function
write:
	mov	4, %g1			! write
1:	ta	0x10
	bcs,a	2f
	 sub	%g0, %o0, %o0
	retl
	 nop
2:	sethi	%hi(linux_check), %g1	! set errno and return -1
	jmp	%g1 + %lo(linux_check)
	 nop
	.size	write, . - write
