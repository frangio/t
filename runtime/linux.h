/*
 * Linux system calls on 32-bit SPARC.
 */
#ifndef LINUX_H
#define LINUX_H

/* Numbers from the Linux kernel's arch/sparc/include/uapi/asm/unistd_32.h. */
enum {
	LINUX_exit = 1,
	LINUX_open = 5,
	LINUX_close = 6,
	LINUX_link = 9,
	LINUX_unlink = 10,
	LINUX_chdir = 12,
	LINUX_brk = 17,
	LINUX_lseek = 19,
	LINUX_getpid = 20,
	LINUX_kill = 37,
	LINUX_stat = 38,
	LINUX_ioctl = 54,
	LINUX_mprotect = 74,
	LINUX_setitimer = 83,
	LINUX_getitimer = 86,
	LINUX_fsync = 95,
	LINUX_rt_sigaction = 102,
	LINUX_rt_sigprocmask = 103,
	LINUX_getcwd = 119,
	LINUX_exit_group = 188,
};

/* The errno values used here (Linux/SPARC shares SunOS's numbering). */
enum {
	LINUX_ENOMEM = 12,
	LINUX_EINVAL = 22,
	LINUX_ENOSYS = 90,
};

/* From arch/sparc/include/uapi/asm/signal.h. */
enum {
	LINUX_SA_RESTART = 2,
	LINUX_SIG_BLOCK = 1,
	LINUX_SIG_SETMASK = 4,
};

enum { LINUX_PAGE_SIZE = 4096 };

/*
 * Make system call `n`. Returns the result, or -errno on failure. Unused
 * arguments may be passed as 0.
 */
long linux_syscall(long n, long a, long b, long c, long d, long e);

/*
 * Turn a Linux result (-errno on failure) into the C convention. The error
 * goes to newlib's errno and to the SunOS one that xt reads (syscalls.c).
 */
long linux_check(long result);

#define SYSCALL(n, a, b, c) linux_check(linux_syscall((n), (long)(a), (long)(b), (long)(c), 0, 0))

#endif
