/*
 * Memory layout of t.elf.
 *
 * xt's text and data go exactly where SunOS loaded them; xt.ld, generated
 * from the file, gives their address and size. The runtime follows, and
 * the heap (sbrk) starts after the runtime, as it did on SunOS.
 */
INCLUDE xt.ld

ENTRY(_start)

PHDRS
{
	xt   PT_LOAD FLAGS(7);	/* rwx: link.c patches xt's text, T runs code in its data */
	text PT_LOAD FLAGS(5);	/* r-x */
	data PT_LOAD FLAGS(6);	/* rw- */
}

SECTIONS
{
	. = XT_IMAGE_ADDR;
	xt_image = .;
	.xt : { KEEP(*(.xt)) } :xt
	ASSERT(SIZEOF(.xt) == XT_IMAGE_SIZE, "xt.bin and xt.ld disagree")
	.xt.bss (NOLOAD) : { . += XT_BSS_SIZE; } :xt

	. = ALIGN(0x1000);
	.text : { *(.text .text.*) } :text
	.rodata : { *(.rodata .rodata.*) } :text

	. = ALIGN(0x1000);
	.data : { *(.data .data.*) } :data
	.bss : { *(.bss .bss.*) *(COMMON) } :data

	/DISCARD/ : { *(.comment) *(.note .note.*) }
}
