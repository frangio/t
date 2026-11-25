/*
 * Start T: set up what SunOS crt0 and libc would have, link xt to this
 * runtime, and call xt's main.
 */
#include <stdio.h>
#include <stdlib.h>

#include "xt.h"

extern char **environ;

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
