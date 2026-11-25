/*
 * SunOS .mul, .div and .rem: signed 32-bit multiply, divide and remainder,
 * which SunOS compilers called because SPARC v7 has no such instructions.
 * Operands in %o0 and %o1, result in %o0; .mul also returns the high word
 * of the product in %o1. Leaf routines: they use only %o registers and %y.
 */
	.text
	.align	4

	.global	.mul
	.type	.mul, #function
.mul:
	smul	%o0, %o1, %o0
	retl
	 rd	%y, %o1
	.size	.mul, . - .mul

	.global	.div
	.type	.div, #function
.div:
	sra	%o0, 31, %o2
	wr	%o2, 0, %y		! sign-extend the dividend into %y
	nop				! %y is not valid for three instructions
	nop
	nop
	retl
	 sdiv	%o0, %o1, %o0
	.size	.div, . - .div

	.global	.rem
	.type	.rem, #function
.rem:
	sra	%o0, 31, %o2
	wr	%o2, 0, %y
	nop
	nop
	nop
	sdiv	%o0, %o1, %o2
	smul	%o2, %o1, %o2
	retl
	 sub	%o0, %o2, %o0
	.size	.rem, . - .rem
