/*
 * Process entry point, in place of SunOS crt0. Linux starts the process
 * with argc at %sp + 64, followed by argv[] and envp[].
 */
	.text
	.align	4
	.global	_start
	.type	_start, #function
_start:
	mov	%g0, %fp		! mark the outermost frame
	ld	[%sp + 64], %o0		! argc
	add	%sp, 68, %o1		! argv
	sll	%o0, 2, %o2
	add	%o2, 4, %o2
	add	%o1, %o2, %o2		! envp = argv + argc + 1
	sub	%sp, 96, %sp		! a minimal frame for the call
	call	t_start
	 nop
	unimp	0			! t_start does not return
	.size	_start, . - _start

/* Called by newlib's exit(); there is nothing to finalize. */
	.global	_fini
	.type	_fini, #function
_fini:
	retl
	 nop
	.size	_fini, . - _fini
