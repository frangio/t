/*
 * Signals and interval timers. Linux/SPARC kept SunOS's signal numbers,
 * masks, sigvec flag bits and timer structures; what differs is how a
 * handler is entered, which sigtramp.S translates.
 */
#include <stdint.h>

#include "linux.h"
#include "sunos.h"

enum { SUNOS_NSIG = 32 };

struct sunos_sigvec {
	void (*sv_handler)(int);
	int sv_mask;
	int sv_flags;
};

/* T's handlers, which sunos_sigtramp calls. */
struct sunos_sigvec sunos_sigvecs[SUNOS_NSIG];

void sunos_sigtramp(int sig);

/* struct sigaction for rt_sigaction on Linux/SPARC. */
struct linux_sigaction {
	void (*sa_handler)(int);
	unsigned long sa_flags;
	unsigned long sa_restorer;
	unsigned long sa_mask[2];
};

int sunos_sigvec(int sig, const struct sunos_sigvec *nsv, struct sunos_sigvec *osv)
{
	if (sig <= 0 || sig >= SUNOS_NSIG) {
		sunos_errno = SUNOS_EINVAL;
		return -1;
	}
	if (nsv != NULL) {
		struct linux_sigaction sa = {
			/* SIG_DFL and SIG_IGN are 0 and 1 on both. */
			.sa_handler = (uintptr_t)nsv->sv_handler <= 1 ? nsv->sv_handler
								     : sunos_sigtramp,
			/* SA_RESTART is SV_INTERRUPT's bit with the opposite meaning. */
			.sa_flags = nsv->sv_flags ^ LINUX_SA_RESTART,
			.sa_mask = { nsv->sv_mask },
		};
		if (linux_check(linux_syscall(LINUX_rt_sigaction, sig, (long)&sa, 0,
					      0, sizeof sa.sa_mask)) < 0)
			return -1;
	}
	if (osv != NULL)
		*osv = sunos_sigvecs[sig];
	if (nsv != NULL)
		sunos_sigvecs[sig] = *nsv;
	return 0;
}

static int set_mask(int how, int mask)
{
	unsigned long set[2] = { (unsigned)mask }, old[2];

	if (linux_check(linux_syscall(LINUX_rt_sigprocmask, how, (long)set,
				      (long)old, sizeof set, 0)) < 0)
		return -1;
	return old[0];
}

int sunos_sigblock(int mask)
{
	return set_mask(LINUX_SIG_BLOCK, mask);
}

int sunos_sigsetmask(int mask)
{
	return set_mask(LINUX_SIG_SETMASK, mask);
}

int sunos_getitimer(int which, void *value)
{
	return SYSCALL(LINUX_getitimer, which, value, 0);
}

int sunos_setitimer(int which, const void *value, void *ovalue)
{
	return SYSCALL(LINUX_setitimer, which, value, ovalue);
}
