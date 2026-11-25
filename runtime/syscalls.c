/*
 * System calls, on top of Linux. These serve both newlib (which calls
 * read, write, sbrk and so on) and xt, whose SunOS system calls map onto
 * Linux/SPARC ones almost unchanged: the call numbers, open flags, errno
 * values and struct stat layout are the same.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stddef.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "linux.h"
#include "sunos.h"

int sunos_errno;

/*
 * Turn a Linux result (-errno on failure) into the C convention. The error
 * goes to newlib's errno and to the SunOS one that xt reads.
 */
static long check(long result)
{
	if (result < 0) {
		sunos_errno = (int)-result;
		errno = (int)-result;
		return -1;
	}
	return result;
}

#define SYSCALL(n, a, b, c) check(linux_syscall((n), (long)(a), (long)(b), (long)(c), 0, 0))

ssize_t read(int fd, void *buf, size_t n)
{
	return SYSCALL(LINUX_read, fd, buf, n);
}

ssize_t write(int fd, const void *buf, size_t n)
{
	return SYSCALL(LINUX_write, fd, buf, n);
}

int open(const char *path, int flags, ...)
{
	va_list ap;
	va_start(ap, flags);
	int mode = va_arg(ap, int);
	va_end(ap);
	return SYSCALL(LINUX_open, path, flags, mode);
}

int close(int fd)
{
	return SYSCALL(LINUX_close, fd, 0, 0);
}

off_t lseek(int fd, off_t offset, int whence)
{
	return SYSCALL(LINUX_lseek, fd, offset, whence);
}

int link(const char *from, const char *to)
{
	return SYSCALL(LINUX_link, from, to, 0);
}

int unlink(const char *path)
{
	return SYSCALL(LINUX_unlink, path, 0, 0);
}

int chdir(const char *path)
{
	return SYSCALL(LINUX_chdir, path, 0, 0);
}

int fsync(int fd)
{
	return SYSCALL(LINUX_fsync, fd, 0, 0);
}

pid_t getpid(void)
{
	return SYSCALL(LINUX_getpid, 0, 0, 0);
}

int kill(pid_t pid, int sig)
{
	return SYSCALL(LINUX_kill, pid, sig, 0);
}

_Noreturn void _exit(int status)
{
	for (;;)
		linux_syscall(LINUX_exit_group, status, 0, 0, 0, 0);
}

/*
 * newlib only uses fstat and isatty to choose buffering for its streams,
 * and only on stdin, stdout and stderr: report terminals.
 */
int fstat(int fd, struct stat *st)
{
	(void)fd;
	memset(st, 0, sizeof *st);
	st->st_mode = S_IFCHR;
	return 0;
}

int isatty(int fd)
{
	(void)fd;
	return 1;
}

/*
 * The heap, shared by newlib's malloc and T, which takes one large block
 * for its two semispaces at startup. T writes compiled code into its heap
 * and runs it, so the heap is made executable as it grows.
 */
void *sbrk(ptrdiff_t increment)
{
	static unsigned long brk;
	const unsigned long page = LINUX_PAGE_SIZE;

	if (brk == 0)
		brk = linux_syscall(LINUX_brk, 0, 0, 0, 0, 0);

	unsigned long old = brk, new = old + increment;
	if (increment > 0) {
		unsigned long start = old & ~(page - 1);
		unsigned long end = (new + page - 1) & ~(page - 1);
		if ((unsigned long)linux_syscall(LINUX_brk, new, 0, 0, 0, 0) != new) {
			check(-LINUX_ENOMEM);
			return (void *)-1;
		}
		if (SYSCALL(LINUX_mprotect, start, end - start, 7 /* rwx */) < 0)
			return (void *)-1;
	}
	brk = new;
	return (void *)old;
}

/* stat(2) into a SunOS struct stat, which has Linux/SPARC's layout. */
int sunos_stat(const char *path, void *buf)
{
	return SYSCALL(LINUX_stat, path, buf, 0);
}

/* ioctl(2), passed through: Linux/SPARC kept SunOS's request numbers. */
int sunos_ioctl(int fd, unsigned long request, void *arg)
{
	return SYSCALL(LINUX_ioctl, fd, request, arg);
}

/*
 * getwd(3): the current directory into buf, which holds MAXPATHLEN (1024)
 * bytes. On failure buf gets a message and the result is NULL.
 */
char *sunos_getwd(char *buf)
{
	if (SYSCALL(LINUX_getcwd, buf, 1024, 0) < 0) {
		strcpy(buf, "getwd: ");
		strncat(buf, sunos_sys_errlist[sunos_errno], 1024 - 8);
		return NULL;
	}
	return buf;
}
