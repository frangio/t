/*
 * Functions T calls for features this port does not support. They fail
 * the way their SunOS versions reported failure.
 */
#include <errno.h>
#include <stddef.h>

#include "include/nlist.h"

/* nlist(3) reads a program's symbol table. T uses it to load compiled C
 * code into a running T. */
int nlist(const char *file, struct nlist *nl)
{
	(void)file;
	(void)nl;
	errno = ENOSYS;
	return -1;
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
