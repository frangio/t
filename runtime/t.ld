/*
 * Memory layout of t.elf.
 *
 * xt's text and data (section .xt, from the xt.S that tools/aout.py
 * generates) go at 0x2000, where SunOS loads every SPARC ZMAGIC file. The
 * runtime follows, and the heap (sbrk) starts after the runtime, as it did
 * on SunOS.
 */
ENTRY(_start)

PHDRS
{
	xt   PT_LOAD FLAGS(7);	/* rwx: link.c patches xt's text, T runs code in its data */
	text PT_LOAD FLAGS(5);	/* r-x */
	data PT_LOAD FLAGS(6);	/* rw- */
}

SECTIONS
{
	.xt 0x2000 : { KEEP(*(.xt)) } :xt
	.xt.bss (NOLOAD) : { KEEP(*(.xt.bss)) } :xt

	. = ALIGN(0x1000);
	.text : { *(.text .text.*) } :text
	.rodata : { *(.rodata .rodata.*) } :text

	. = ALIGN(0x1000);
	.data : { *(.data .data.*) } :data
	.bss : { *(.bss .bss.*) *(COMMON) } :data

	/DISCARD/ : { *(.comment) *(.note .note.*) }
}
