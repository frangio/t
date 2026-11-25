/*
 * Start T: set up what SunOS crt0 and libc would have, and call xt's main.
 *
 * tools/aout.py has already linked xt's references to SunOS's shared C
 * library to this runtime, and xt.S, which it generates, defines the
 * addresses of xt's _main and _environ.
 */
#include <stdio.h>
#include <stdlib.h>

extern char **xt_environ;
int xt_main(int argc, char **argv, char **envp);

extern char **environ;

_Noreturn void t_start(int argc, char **argv, char **envp);

_Noreturn void t_start(int argc, char **argv, char **envp)
{
	environ = envp;
	xt_environ = envp;

	/* T also writes to file descriptor 1 directly; keep printf in step. */
	setvbuf(stdout, NULL, _IONBF, 0);

	exit(xt_main(argc, argv, envp));
}
