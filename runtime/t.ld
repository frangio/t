/*
 * Memory layout of t.elf.
 *
 * The T image (section .xt, from the image.S that tools/omagic.py
 * generates) goes at 0x2000, where SunOS loaded every SPARC ZMAGIC file.
 * The runtime follows, and the heap (sbrk) starts after the runtime, as it
 * did on SunOS.
 */
ENTRY(_start)

PHDRS
{
	xt   PT_LOAD FLAGS(7);	/* rwx: T runs code in its data */
	text PT_LOAD FLAGS(5);	/* r-x */
	data PT_LOAD FLAGS(6);	/* rw- */
}

SECTIONS
{
	.xt 0x2000 : { KEEP(*(.xt)) } :xt

	. = ALIGN(0x1000);
	.text : { *(.text .text.*) } :text
	.rodata : { *(.rodata .rodata.*) } :text

	. = ALIGN(0x1000);
	.data : { *(.data .data.*) } :data
	.bss : { *(.bss .bss.*) *(COMMON) } :data

	/DISCARD/ : { *(.comment) *(.note .note.*) }
}
