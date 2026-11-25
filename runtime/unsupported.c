/*
 * SunOS functions that xt imports for features this port does not
 * support. They fail the way the SunOS versions report failure.
 */
#include "linux.h"
#include "sunos.h"

/* nlist(3) reads a program's symbol table. T uses it to load compiled C
 * code into a running T. */
int sunos_nlist(const char *file, void *nl)
{
	(void)file;
	(void)nl;
	sunos_errno = LINUX_ENOSYS;
	return -1;
}

/* system(3) runs a shell command; there is no SPARC shell to run. */
int sunos_system(const char *command)
{
	(void)command;
	sunos_errno = LINUX_ENOSYS;
	return -1;
}
