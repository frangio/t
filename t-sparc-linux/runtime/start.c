/*
 * Start T: set up what SunOS crt0 would have, and call main, from the
 * distribution's sparcassist.c, which allocates the heaps and calls
 * start_t (sparc_start_t.s) to enter the T image.
 */
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv, char **envp);

extern char **environ;

_Noreturn void t_start(int argc, char **argv, char **envp);

_Noreturn void t_start(int argc, char **argv, char **envp)
{
	environ = envp;

	/* T also writes to file descriptor 1 directly; keep printf in step. */
	setvbuf(stdout, NULL, _IONBF, 0);

	exit(main(argc, argv, envp));
}
