/*
 * Start T: set up what SunOS crt0, ld.so and libc would have, and call
 * xt's main.
 *
 * Linking xt to this runtime is ld.so's job. Each of xt's dynamic
 * relocations names an imported symbol; look it up in the table below and
 * patch the instruction or the procedure linkage table entry to refer to
 * our definition. The structures are those of SunOS 4 <link.h> and
 * <a.out.h>.
 */
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "sunos.h"

struct link_dynamic {
	int32_t ld_version;
	void *ldd;
	struct link_dynamic_2 *ld_2;
	void *ld_entry;
};

/* Fields marked "offset" count from the start of text (xt_image). */
struct link_dynamic_2 {
	void *ld_loaded;
	int32_t ld_need;
	int32_t ld_rules;
	void *ld_got;
	void *ld_plt;
	int32_t ld_rel;      /* offset: first relocation */
	int32_t ld_hash;     /* offset: end of relocations */
	int32_t ld_stab;     /* offset: symbol table */
	int32_t ld_stab_hash;
	int32_t ld_buckets;
	int32_t ld_symbols;  /* offset: symbol names */
	int32_t ld_symb_size;
	int32_t ld_text;
};

struct nlist {
	int32_t n_strx;
	uint8_t n_type;
	int8_t n_other;
	int16_t n_desc;
	uint32_t n_value;
};

struct reloc_info_sparc {
	uint32_t r_address;
	uint32_t r_info;     /* index:24 extern:1 unused:2 type:5 */
	int32_t r_addend;
};

#define R_INDEX(info) ((info) >> 8)
#define R_EXTERN(info) (((info) >> 7) & 1)
#define R_TYPE(info) ((info) & 0x1f)

enum { RELOC_HI22 = 8, RELOC_LO10 = 11, RELOC_JMP_SLOT = 22 };

/*
 * The T executable in memory. t.ld places xt's text and data where SunOS
 * loaded them; xt.S, generated from the file by tools/aout.py, defines
 * these symbols.
 */
extern char xt_image[];                 /* start of text (the a.out header) */
extern struct link_dynamic xt_dynamic;  /* __DYNAMIC: what ld.so read */
extern char **xt_environ;               /* _environ */
int xt_main(int argc, char **argv, char **envp); /* _main */

extern char **environ;

struct import {
	const char *name; /* SunOS name, with the C compiler's leading _ */
	void *address;
};

static const struct import imports[] = {
	/* Integer arithmetic */
	{ ".div", sunos_div },
	{ ".mul", sunos_mul },
	{ ".rem", sunos_rem },

	/* Data */
	{ "__ctype_", (void *)sunos_ctype },
	{ "__iob", sunos_iob },
	{ "_errno", &sunos_errno },
	{ "_sys_errlist", (void *)sunos_sys_errlist },

	/* Processes */
	{ "__exit", _exit },
	{ "_exit", exit },
	{ "_getenv", getenv },
	{ "_sbrk", sbrk },
	{ "_system", sunos_system },

	/* Files */
	{ "_chdir", chdir },
	{ "_close", close },
	{ "_fsync", fsync },
	{ "_getwd", sunos_getwd },
	{ "_ioctl", sunos_ioctl },
	{ "_link", link },
	{ "_open", open },
	{ "_read", read },
	{ "_stat", sunos_stat },
	{ "_unlink", unlink },
	{ "_write", write },

	/* Standard I/O and strings */
	{ "__filbuf", sunos_filbuf },
	{ "_atoi", atoi },
	{ "_printf", printf },
	{ "_sprintf", sprintf },
	{ "_sscanf", sunos_sscanf },
	{ "_strcmp", strcmp },

	/* Signals and timers */
	{ "_getitimer", sunos_getitimer },
	{ "_setitimer", sunos_setitimer },
	{ "_sigblock", sunos_sigblock },
	{ "_sigsetmask", sunos_sigsetmask },
	{ "_sigvec", sunos_sigvec },

	/* Users */
	{ "_getlogin", sunos_getlogin },
	{ "_getpwnam", sunos_getpwnam },

	/* Symbol tables */
	{ "_nlist", sunos_nlist },
};

_Noreturn static void fail(const char *message, const char *detail)
{
	fprintf(stderr, "t: %s%s\n", message, detail);
	_exit(127);
}

static uint32_t lookup(const char *name)
{
	for (size_t i = 0; i < sizeof imports / sizeof imports[0]; i++)
		if (strcmp(imports[i].name, name) == 0)
			return (uint32_t)imports[i].address;
	fail("xt imports a symbol this runtime does not provide: ", name);
}

/* Replace the 22-bit immediate of a sethi instruction. */
static void put_hi22(uint32_t *insn, uint32_t value)
{
	*insn = (*insn & ~0x3fffffu) | (value >> 10);
}

/* Replace the low 10 bits of an instruction's 13-bit immediate. */
static void put_lo10(uint32_t *insn, uint32_t value)
{
	*insn = (*insn & ~0x3ffu) | (value & 0x3ff);
}

/* Fill a 12-byte procedure linkage table entry with a jump to target. */
static void put_jump(uint32_t *entry, uint32_t target)
{
	entry[0] = 0x03000000 | (target >> 10);   /* sethi %hi(target), %g1 */
	entry[1] = 0x81c06000 | (target & 0x3ff); /* jmp %g1 + %lo(target) */
	entry[2] = 0x01000000;                    /* nop */
}

static void xt_link(void)
{
	const struct link_dynamic_2 *ld = xt_dynamic.ld_2;
	const struct reloc_info_sparc *r = (const void *)(xt_image + ld->ld_rel);
	const struct reloc_info_sparc *end = (const void *)(xt_image + ld->ld_hash);
	const struct nlist *symbols = (const void *)(xt_image + ld->ld_stab);
	const char *names = xt_image + ld->ld_symbols;

	if (xt_dynamic.ld_version != 3)
		fail("unsupported __DYNAMIC version", "");

	for (; r < end; r++) {
		uint32_t *where = (uint32_t *)r->r_address;
		const char *name = names + symbols[R_INDEX(r->r_info)].n_strx;

		if (!R_EXTERN(r->r_info))
			fail("relocation not against a symbol: ", name);
		switch (R_TYPE(r->r_info)) {
		case RELOC_JMP_SLOT:
			put_jump(where, lookup(name));
			break;
		case RELOC_HI22:
			put_hi22(where, lookup(name) + r->r_addend);
			break;
		case RELOC_LO10:
			put_lo10(where, lookup(name) + r->r_addend);
			break;
		default:
			fail("unsupported relocation type for ", name);
		}
	}
}

_Noreturn void t_start(int argc, char **argv, char **envp);

_Noreturn void t_start(int argc, char **argv, char **envp)
{
	environ = envp;
	xt_environ = envp;

	/* T also writes to file descriptor 1 directly; keep printf in step. */
	setvbuf(stdout, NULL, _IONBF, 0);

	xt_link();
	exit(xt_main(argc, argv, envp));
}
