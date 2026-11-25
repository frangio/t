/*
 * System calls, on top of Linux: first those xt imports, whose SunOS
 * versions map onto Linux/SPARC ones almost unchanged (the call numbers,
 * open flags, errno values and struct stat layout are the same), then the
 * ones only newlib needs. read and write are in linux.S.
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

long linux_check(long result)
{
	if (result < 0) {
		sunos_errno = (int)-result;
		errno = (int)-result;
		return -1;
	}
	return result;
}

int open(const char *path, int flags, ...)
{
	int mode = 0;

	if (flags & O_CREAT) {
		va_list ap;
		va_start(ap, flags);
		mode = va_arg(ap, int);
		va_end(ap);
	}
	return SYSCALL(LINUX_open, path, flags, mode);
}

int close(int fd)
{
	return SYSCALL(LINUX_close, fd, 0, 0);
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

_Noreturn void _exit(int status)
{
	for (;;)
		linux_syscall(LINUX_exit_group, status, 0, 0, 0, 0);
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
	if ((unsigned long)linux_syscall(LINUX_brk, new, 0, 0, 0, 0) != new) {
		linux_check(-LINUX_ENOMEM);
		return (void *)-1;
	}
	brk = new;
	if (increment > 0) {
		unsigned long start = old & ~(page - 1);
		unsigned long end = (new + page - 1) & ~(page - 1);
		if (SYSCALL(LINUX_mprotect, start, end - start, 7 /* rwx */) < 0)
			return (void *)-1;
	}
	return (void *)old;
}

/* stat(2) into a SunOS struct stat, which has Linux/SPARC's layout. */
int sunos_stat(const char *path, void *buf)
{
	return SYSCALL(LINUX_stat, path, buf, 0);
}

/*
 * ioctl(2). T declares the request as rep/extend, so it passes the address
 * of its FIONREAD constant instead of the value. Linux/SPARC kept SunOS's
 * request numbers.
 */
int sunos_ioctl(int fd, const unsigned long *request, void *arg)
{
	return SYSCALL(LINUX_ioctl, fd, *request, arg);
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

/* Only newlib calls these. */

/*
 * newlib gives stdin, stdout and stderr a seek function, but only seeks
 * streams that fopen opened, and nothing here opens one.
 */
off_t lseek(int fd, off_t offset, int whence)
{
	(void)fd;
	(void)offset;
	(void)whence;
	errno = ESPIPE;
	return -1;
}

/*
 * newlib's abort() raises SIGABRT with kill(getpid(), SIGABRT): exit with
 * the status a shell gives a process killed by sig.
 */
pid_t getpid(void)
{
	return 1;
}

int kill(pid_t pid, int sig)
{
	(void)pid;
	_exit(128 + sig);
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
