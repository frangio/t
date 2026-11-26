/*
 * Entering T, after Yale's mips_start_t.s.
 *
 * T's registers (aarch64/sources/comp/back_end/a64bookkeep.t): P is x0 and
 * the argument registers A1, A2... are x1, x2...; SCRATCH is x19; the C
 * stack, SSP, is SP. T keeps addresses in 32 bits, so everything it sees
 * lies below 4 GB.
 */
	.text

/*
 * void start_t(heap1, heap2, heap_size, argc, argv, debug, stack)
 *
 * Switch to STACK, which T can address, and call big_bang with the first
 * six arguments in A1..A6 and the address of interrupt_handler in SCRATCH.
 */
	.global	start_t
	.type	start_t, %function
	.p2align 2
start_t:
	mov	sp, x6
	mov	x6, x5
	mov	x5, x4
	mov	x4, x3
	mov	x3, x2
	mov	x2, x1
	mov	x1, x0
	adr	x19, interrupt_handler
	ldr	x0, =big_bang		// the closure in P
	b	enter
	.size	start_t, . - start_t

/* Jump to the code of the closure in P, at its template plus 2. */
enter:
	ldur	w17, [x0, #-2]
	add	x17, x17, #2
	br	x17

/*
 * interrupt_handler(signal, code, regs), called from C (t_sigtramp in
 * glue.c): call interrupt_dispatcher with the signal in A2, the code in A3
 * and the interrupted registers in A4, and return to C. T uses the
 * registers C preserves, so save them.
 */
	.global	interrupt_handler
	.type	interrupt_handler, %function
	.p2align 2
interrupt_handler:
	stp	x29, x30, [sp, #-96]!
	stp	x19, x20, [sp, #16]
	stp	x21, x22, [sp, #32]
	stp	x23, x24, [sp, #48]
	stp	x25, x26, [sp, #64]
	stp	x27, x28, [sp, #80]
	mov	x4, x2
	mov	x3, x1
	mov	x2, x0
	ldr	x0, =interrupt_dispatcher
	ldur	w17, [x0, #-2]
	add	x17, x17, #2
	blr	x17
	ldp	x19, x20, [sp, #16]
	ldp	x21, x22, [sp, #32]
	ldp	x23, x24, [sp, #48]
	ldp	x25, x26, [sp, #64]
	ldp	x27, x28, [sp, #80]
	ldp	x29, x30, [sp], #96
	ret
	.size	interrupt_handler, . - interrupt_handler
	.ltorg
