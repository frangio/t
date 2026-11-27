/*
 * Signals and interval timers: the Linux system calls, in the C
 * convention, with one change. rt_sigaction installs t_sigtramp in place of
 * each handler T gives it, and t_sigtramp calls T's handler.
 */
#include <stddef.h>
#include <stdint.h>

#include "linux.h"

enum { NSIG = 32 };

/*
 * The T handler of each signal whose Linux handler is t_sigtramp: the one
 * part of a sigaction that Linux does not keep, since it has t_sigtramp in
 * its place.
 */
void (*t_handlers[NSIG])(int);

void t_sigtramp(int sig);

/* struct sigaction on Linux/SPARC. */
struct linux_sigaction {
	void (*sa_handler)(int);
	unsigned long sa_flags;
	unsigned long sa_restorer;
	unsigned long sa_mask[2];
};

int rt_sigaction(int sig, const struct linux_sigaction *act, struct linux_sigaction *oact,
		 unsigned long size)
{
	struct linux_sigaction sa;
	void (*handler)(int);
	unsigned long all[2] = { ~0ul, ~0ul }, mask[2];
	long result;

	if (sig <= 0 || sig >= NSIG)
		return linux_check(-LINUX_EINVAL);
	if (act != NULL) {
		sa = *act;
		/* SIG_DFL and SIG_IGN are 0 and 1. */
		if ((uintptr_t)act->sa_handler > 1)
			sa.sa_handler = t_sigtramp;
	}

	/*
	 * With every signal blocked, none, pending or new, reaches t_sigtramp
	 * until Linux's handler and t_handlers agree again, whether
	 * rt_sigaction succeeds or fails.
	 */
	if (linux_check(linux_syscall(LINUX_rt_sigprocmask, LINUX_SIG_BLOCK,
				      (long)all, (long)mask, sizeof mask, 0)) < 0)
		return -1;
	handler = t_handlers[sig];
	if (act != NULL && sa.sa_handler == t_sigtramp)
		t_handlers[sig] = act->sa_handler;
	/* Linux/SPARC takes a restorer before the size; handlers return
	 * through sigreturn instead. */
	result = linux_syscall(LINUX_rt_sigaction, sig, act != NULL ? (long)&sa : 0,
			       (long)oact, 0, size);
	if (result < 0)
		t_handlers[sig] = handler;
	linux_syscall(LINUX_rt_sigprocmask, LINUX_SIG_SETMASK, (long)mask, 0,
		      sizeof mask, 0);
	if (linux_check(result) < 0)
		return -1;
	if (oact != NULL && oact->sa_handler == t_sigtramp)
		oact->sa_handler = handler;
	return 0;
}

int rt_sigprocmask(int how, const unsigned long *set, unsigned long *oset, unsigned long size)
{
	return SYSCALL4(LINUX_rt_sigprocmask, how, set, oset, size);
}

int getitimer(int which, void *value)
{
	return SYSCALL(LINUX_getitimer, which, value, 0);
}

int setitimer(int which, const void *value, void *ovalue)
{
	return SYSCALL(LINUX_setitimer, which, value, ovalue);
}
