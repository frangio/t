/*
 * t_sigtramp: the Linux handler for every signal T handles. It calls T's
 * handler as handler(sig, 0, regs), with regs Linux's saved registers
 * (struct pt_regs), from a register window one save away from the
 * interrupted one, whose ins are the interrupted outs, and with the
 * interrupted window flushed to the stack at its %sp and reloaded from
 * there on return. T's handler relies on all of this, as it did on SunOS
 * libc's _sigtramp: it reads and sets bits of the interrupted %i7 in
 * memory, restores into the interrupted window, and when it throws out of
 * a signal restores twice to get back to it.
 *
 * Linux enters with the interrupted window's ins and locals, %o0 = signal,
 * %o2 = the saved registers (followed by the signal mask) and %sp = the
 * signal frame.
 */
	.text
	.align	4
	.global	t_sigtramp
	.type	t_sigtramp, #function
t_sigtramp:
	save	%sp, -96, %sp
	mov	%i0, %l0		! signal
	mov	%i2, %l1		! pt_regs
	mov	%i6, %l2		! signal frame

	! The interrupted outs become our ins, and %fp the interrupted %sp.
	ldd	[%l1 + 48], %i0
	ldd	[%l1 + 56], %i2
	ldd	[%l1 + 64], %i4
	ldd	[%l1 + 72], %i6
	ta	3			! flush windows: the interrupted one goes to %fp

	sll	%l0, 2, %o0		! t_handlers[signal]
	set	t_handlers, %o1
	ld	[%o1 + %o0], %o4
	mov	%l0, %o0
	mov	%g0, %o1
	mov	%l1, %o2
	call	%o4
	 mov	%g0, %o3

	! Return through sigreturn (without SA_SIGINFO Linux builds the old
	! frame), with the interrupted window reloaded from its %sp.
	ta	3
	mov	%l2, %i0
	restore
	mov	%o0, %sp
	mov	216, %g1		! sigreturn
	ta	0x10
	.size	t_sigtramp, . - t_sigtramp
