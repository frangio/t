/*
 * SunOS functions that xt imports for features this port does not
 * support. They fail the way the SunOS versions report failure.
 */
#include "sunos.h"

/* nlist(3) reads a program's symbol table. T uses it to load compiled C
 * code into a running T. */
int sunos_nlist(const char *file, void *nl)
{
	(void)file;
	(void)nl;
	sunos_errno = SUNOS_ENOSYS;
	return -1;
}

/*
 * system(3) runs a shell command; there is no SPARC shell to run. A null
 * command asks whether there is a shell.
 */
int sunos_system(const char *command)
{
	if (command == NULL)
		return 0;
	sunos_errno = SUNOS_ENOSYS;
	return -1;
}
