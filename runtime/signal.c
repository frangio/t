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

/*
 * The T handler of each signal whose Linux handler is sunos_sigtramp, which
 * it calls: the one part of a sigvec that Linux does not keep, since it
 * has sunos_sigtramp in its place.
 */
void (*sunos_handlers[SUNOS_NSIG])(int);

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
	struct linux_sigaction sa, old;
	void (*handler)(int);
	unsigned long all[2] = { ~0ul, ~0ul }, mask[2];
	long result;

	if (sig <= 0 || sig >= SUNOS_NSIG) {
		sunos_errno = SUNOS_EINVAL;
		return -1;
	}
	if (nsv != NULL)
		sa = (struct linux_sigaction){
			/* SIG_DFL and SIG_IGN are 0 and 1 on both. */
			.sa_handler = (uintptr_t)nsv->sv_handler <= 1 ? nsv->sv_handler
								     : sunos_sigtramp,
			/* SA_RESTART is SV_INTERRUPT's bit with the opposite meaning. */
			.sa_flags = nsv->sv_flags ^ LINUX_SA_RESTART,
			.sa_mask = { nsv->sv_mask },
		};

	/*
	 * With every signal blocked, none, pending or new, reaches
	 * sunos_sigtramp until Linux's handler and sunos_handlers agree
	 * again, whether rt_sigaction succeeds or fails.
	 */
	if (linux_check(linux_syscall(LINUX_rt_sigprocmask, LINUX_SIG_BLOCK,
				      (long)all, (long)mask, sizeof mask, 0)) < 0)
		return -1;
	handler = sunos_handlers[sig];
	if (nsv != NULL && sa.sa_handler == sunos_sigtramp)
		sunos_handlers[sig] = nsv->sv_handler;
	result = linux_syscall(LINUX_rt_sigaction, sig, nsv != NULL ? (long)&sa : 0,
			       (long)&old, 0, sizeof sa.sa_mask);
	if (result < 0)
		sunos_handlers[sig] = handler;
	linux_syscall(LINUX_rt_sigprocmask, LINUX_SIG_SETMASK, (long)mask, 0,
		      sizeof mask, 0);
	if (linux_check(result) < 0)
		return -1;

	/* Linux's disposition, which it resets on delivery with SV_RESETHAND. */
	if (osv != NULL)
		*osv = (struct sunos_sigvec){
			.sv_handler = old.sa_handler == sunos_sigtramp ? handler
								      : old.sa_handler,
			.sv_mask = old.sa_mask[0],
			.sv_flags = old.sa_flags ^ LINUX_SA_RESTART,
		};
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
