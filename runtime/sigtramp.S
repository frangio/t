/*
 * sunos_sigtramp: the Linux handler for every signal T handles. It calls
 * T's handler the way SunOS 4 did: handler(sig, code, scp, addr), with scp
 * a SunOS sigcontext, from a register window one save away from the
 * interrupted one, whose ins are the interrupted outs, and with the
 * interrupted window flushed to the stack at sc_sp and reloaded from there
 * on return. T's handler relies on all of this: it reads and sets bits of
 * the interrupted %i7 in memory, restores into the interrupted window, and
 * when it throws out of a signal restores twice to get back to it.
 *
 * Linux enters with the interrupted window's ins and locals, %o0 = signal,
 * %o2 = the saved registers (struct pt_regs, followed by the signal mask)
 * and %sp = the signal frame. code and addr are always 0; T ignores them.
 */
	.text
	.align	4
	.global	sunos_sigtramp
	.type	sunos_sigtramp, #function
sunos_sigtramp:
	save	%sp, -(96 + 40), %sp	! frame + struct sigcontext
	mov	%i0, %l0		! signal
	mov	%i2, %l1		! pt_regs
	mov	%i6, %l2		! signal frame

	! The interrupted outs become our ins, and %fp the interrupted %sp.
	ldd	[%l1 + 48], %i0
	ldd	[%l1 + 56], %i2
	ldd	[%l1 + 64], %i4
	ldd	[%l1 + 72], %i6
	ta	3			! flush windows: the interrupted one goes to %fp

	add	%sp, 96, %o2		! struct sigcontext
	st	%g0, [%o2 + 0]		! sc_onstack
	ld	[%l1 + 80], %o0
	st	%o0, [%o2 + 4]		! sc_mask
	st	%fp, [%o2 + 8]		! sc_sp
	ld	[%l1 + 4], %o0
	st	%o0, [%o2 + 12]		! sc_pc
	ld	[%l1 + 8], %o0
	st	%o0, [%o2 + 16]		! sc_npc
	ld	[%l1 + 0], %o0
	st	%o0, [%o2 + 20]		! sc_psr
	ld	[%l1 + 20], %o0
	st	%o0, [%o2 + 24]		! sc_g1
	ld	[%l1 + 48], %o0
	st	%o0, [%o2 + 28]		! sc_o0
	st	%g0, [%o2 + 32]		! sc_wbcnt: no windows saved here

	sll	%l0, 2, %o0		! sunos_sigvecs[signal].sv_handler
	sll	%l0, 3, %o1
	add	%o0, %o1, %o0
	set	sunos_sigvecs, %o1
	ld	[%o1 + %o0], %o4
	mov	%l0, %o0
	mov	%g0, %o1
	call	%o4
	 mov	%g0, %o3

	! Return as sigcleanup did, reloading the interrupted window from
	! sc_sp; T never changes the rest of the sigcontext.
	ta	3
	mov	%l2, %i0
	restore
	mov	%o0, %sp
	mov	216, %g1		! sigreturn
	ta	0x10
	.size	sunos_sigtramp, . - sunos_sigtramp
