/*
 * Functions T calls for features this port does not support. They fail
 * the way their SunOS versions reported failure.
 */
#include <errno.h>
#include <stddef.h>

/*
 * The distribution's dynload.c loads compiled C code into a running T
 * (LOAD-FOREIGN) with SunOS's ld and reads symbol tables with nlist(3).
 * nlistone finds a function in a symbol table, returning 0 if it is not
 * there; loadhelp returns 0 on success and more otherwise.
 */
unsigned long nlistone(const char *file, const char *function)
{
	(void)file;
	(void)function;
	return 0;
}

int loadhelp(const char *obj, const char *reloc, const char *tmp, const char *libs,
	     const char *other)
{
	(void)obj;
	(void)reloc;
	(void)tmp;
	(void)libs;
	(void)other;
	errno = ENOSYS;
	return 1;
}

/* vadvise(2) advises SunOS's pager how the program will touch memory, as
 * T does around garbage collections. */
int vadvise(int advice)
{
	(void)advice;
	return 0;
}

/*
 * system(3) runs a shell command; there is no SPARC shell to run. A null
 * command asks whether there is a shell.
 */
int system(const char *command)
{
	if (command == NULL)
		return 0;
	errno = ENOSYS;
	return -1;
}
