/*
 * Memory layout of t.elf.
 *
 * The T image (sections .xt.text and .xt.data, from the *-elf.o object that
 * objcopy makes, see Makefile) goes at 0x2000, where SunOS loaded every
 * SPARC ZMAGIC file. Its data must follow its text directly, as in the
 * a.out object: references into the data are offsets from the text.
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
	.xt 0x2000 : {
		KEEP(*(.xt.text))
		xt_text_end = .;
		KEEP(*(.xt.data))
	} :xt
	/* .xt.data is 8-byte aligned: anything else would pad it away. */
	ASSERT(xt_text_end % 8 == 0, "T image data does not follow its text")

	. = ALIGN(0x1000);
	.text : { *(.text .text.*) } :text
	.rodata : { *(.rodata .rodata.*) } :text

	. = ALIGN(0x1000);
	.data : { *(.data .data.*) } :data
	.bss : { *(.bss .bss.*) *(COMMON) } :data

	/DISCARD/ : { *(.comment) *(.note .note.*) }
}
