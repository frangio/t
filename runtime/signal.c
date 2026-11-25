/*
 * Signals and interval timers.
 *
 * Not delivered yet: T's handlers are recorded and reported back by
 * sigvec, and the signal mask is tracked, but no signal ever reaches T and
 * timers never fire. So Ctrl-C does not interrupt T, (time ...) measures
 * nothing, and a fault such as a bad memory reference ends the process
 * instead of entering T's error REPL.
 */
#include <string.h>

#include "linux.h"
#include "sunos.h"

enum { SUNOS_NSIG = 32 };

struct sunos_sigvec {
	void (*sv_handler)(int);
	int sv_mask;
	int sv_flags;
};

struct sunos_timeval {
	long tv_sec;
	long tv_usec;
};

struct sunos_itimerval {
	struct sunos_timeval it_interval;
	struct sunos_timeval it_value;
};

static struct sunos_sigvec handlers[SUNOS_NSIG];
static int blocked;

int sunos_sigvec(int sig, const struct sunos_sigvec *nsv, struct sunos_sigvec *osv)
{
	if (sig <= 0 || sig >= SUNOS_NSIG) {
		sunos_errno = LINUX_EINVAL;
		return -1;
	}
	if (osv != NULL)
		*osv = handlers[sig];
	if (nsv != NULL)
		handlers[sig] = *nsv;
	return 0;
}

int sunos_sigblock(int mask)
{
	int old = blocked;

	blocked |= mask;
	return old;
}

int sunos_sigsetmask(int mask)
{
	int old = blocked;

	blocked = mask;
	return old;
}

int sunos_getitimer(int which, struct sunos_itimerval *value)
{
	(void)which;
	memset(value, 0, sizeof *value);
	return 0;
}

int sunos_setitimer(int which, const struct sunos_itimerval *value,
		    struct sunos_itimerval *ovalue)
{
	(void)which;
	(void)value;
	if (ovalue != NULL)
		memset(ovalue, 0, sizeof *ovalue);
	return 0;
}
