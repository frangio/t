/*
 * The C side of T on AArch64 Linux: main, after Yale's pmaxassist.c, which
 * allocates the heaps and enters the T image through start_t (start.S),
 * and the C functions T calls.
 *
 * T keeps addresses in 32 bits, so main puts all it hands T below 1 GB:
 * the heaps, a C stack, and copies of the arguments and environment. The
 * executable itself is linked low (it is static and not position
 * independent).
 *
 * T's view of Linux (the sys/unix_*.t files it shares with SPARC) is
 * Linux/SPARC's: its signal numbers, open flags and the 32-bit layouts of
 * struct sigaction, itimerval and stat. The t_ functions below translate;
 * build.sh points T's calls to them.
 */
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <ucontext.h>
#include <unistd.h>

#define MIN_HEAP_SIZE (512 * 1024)
#define DEFAULT_HEAP_SIZE (16 * 1024 * 1024)
#define LOW_BASE 0x04000000ul		/* first address main tries for T's memory */
#define LOW_LIMIT 0x40000000ul		/* T needs it below 1 GB */
#define LOW_STEP 0x01000000ul
#define STACK_SIZE (8 * 1024 * 1024)
#define STRINGS_SIZE (1024 * 1024)

_Noreturn void start_t(void *heap1, void *heap2, long heap_size, long argc, uint32_t *argv,
		       long debug, void *stack);
void interrupt_handler(long sig, long code, void *regs);

extern char **environ;

/* Take SIZE bytes, aligned to 8, from the space from *P to END. */
static void *take(char **p, char *end, size_t size)
{
	char *q = (char *)(((uintptr_t)*p + 7) & ~(uintptr_t)7);

	if (q + size > end) {
		fprintf(stderr, "T: arguments and environment too large\n");
		exit(1);
	}
	*p = q + size;
	return q;
}

/* Copy V, which ends with NULL, and its strings, from *P to END. */
static char **copy_strings(char **v, char **p, char *end)
{
	size_t n = 0;
	char **copy;

	while (v[n] != NULL)
		n++;
	copy = take(p, end, (n + 1) * sizeof *copy);
	for (size_t i = 0; i < n; i++) {
		size_t len = strlen(v[i]) + 1;
		copy[i] = memcpy(take(p, end, len), v[i], len);
	}
	copy[n] = NULL;
	return copy;
}

int main(int argc, char **argv)
{
	long heap_size = DEFAULT_HEAP_SIZE, total;
	int debug = 0;
	char *low, *strings;
	uint32_t *low_argv;

	for (char **av = argv + 1; *av != NULL; av++) {
		if (!strcmp(*av, "-h") || !strcmp(*av, "-heap")) {
			if (av[1] != NULL)
				heap_size = atol(*++av);
		} else if (!strcmp(*av, "-d"))
			debug = -1;
	}
	if (heap_size < MIN_HEAP_SIZE)
		heap_size = MIN_HEAP_SIZE;
	heap_size &= ~63l;
	if ((unsigned long)heap_size > (LOW_LIMIT - LOW_BASE - STACK_SIZE - STRINGS_SIZE) / 2) {
		fprintf(stderr, "T: heaps of %ld bytes do not fit below 1 GB\n", heap_size);
		exit(1);
	}
	total = STACK_SIZE + STRINGS_SIZE + 2 * heap_size;

	/*
	 * Code goes in the heaps, which therefore need to be executable.
	 * Linux/arm64 randomizes brk across 1 GB, so step past it if needed.
	 */
	low = MAP_FAILED;
	for (unsigned long addr = LOW_BASE; addr + (unsigned long)total <= LOW_LIMIT;
	     addr += LOW_STEP) {
		void *p = mmap((void *)addr, total, PROT_READ | PROT_WRITE | PROT_EXEC,
			       MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED_NOREPLACE, -1, 0);
		if (p == (void *)addr) {
			low = p;
			break;
		}
		if (p != MAP_FAILED)
			munmap(p, total);
	}
	if (low == MAP_FAILED) {
		fprintf(stderr, "T could not allocate two heaps of %ld bytes.\n", heap_size);
		exit(1);
	}

	strings = low + STACK_SIZE;
	{
		char *p = strings, *end = strings + STRINGS_SIZE, **v;

		v = copy_strings(argv, &p, end);
		environ = copy_strings(environ, &p, end);
		/* T reads argv as 32-bit pointers. */
		low_argv = take(&p, end, (argc + 1) * sizeof *low_argv);
		for (int i = 0; i <= argc; i++)
			low_argv[i] = (uint32_t)(uintptr_t)v[i];
	}

	/* T also writes to file descriptor 1 directly; keep printf in step. */
	setvbuf(stdout, NULL, _IONBF, 0);

	{
		char *heap1 = strings + STRINGS_SIZE;
		start_t(heap1, heap1 + heap_size, heap_size, argc, low_argv, debug,
			low + STACK_SIZE);
	}
}

void gc_interrupt(void)
{
}

void get_unix_error_msg(char *t, int size)
{
	const char *s = strerror(errno);
	int i = 0;

	while (i < size && (*t++ = *s++) != '\0')
		i++;
}

int flush_icache(char *addr, int nbytes)
{
	__builtin___clear_cache(addr, addr + nbytes);
	return 0;
}

unsigned long nlistone(const char *file, const char *function)
{
	(void)file;
	(void)function;
	return 0;
}

int loadhelp(const char *obj, const char *reloc, const char *tmp, const char *libs,
	     const char *other)
{
	(void)obj;
	(void)reloc;
	(void)tmp;
	(void)libs;
	(void)other;
	errno = ENOSYS;
	return 1;
}

/*
 * Floating point, as Yale's float.c, with T's 32-bit integers. T's heap
 * flonums are only 4-byte aligned.
 */
typedef double __attribute__((aligned(4))) t_double;

void fladd(t_double *z, const t_double *x, const t_double *y) { *z = *x + *y; }
void flsubtract(t_double *z, const t_double *x, const t_double *y) { *z = *x - *y; }
void flmultiply(t_double *z, const t_double *x, const t_double *y) { *z = *x * *y; }
void fldivide(t_double *z, const t_double *x, const t_double *y) { *z = *x / *y; }
int flless(double x, double y) { return x < y; }
int flequal(double x, double y) { return x == y; }
int flgreater(double x, double y) { return x > y; }
int fix(double x) { return (int)x; }
void t_flote(int x, t_double *result) { *result = x; }
int t_isnan(double x) { return isnan(x) != 0; }
int t_isinf(double x) { return isinf(x) != 0; }

#define MATH(name) void c_##name(const t_double *x, t_double *result) { *result = name(*x); }
MATH(sin) MATH(cos) MATH(tan) MATH(asin) MATH(acos) MATH(atan) MATH(exp) MATH(log) MATH(sqrt)

void hack_sprintf(char *a, const char *b, const t_double *c)
{
	sprintf(a, b, (double)*c);
}

/* User time in units of 8196 microseconds, as float.c's usertime. */
unsigned int usertime(void)
{
	struct rusage ru;

	getrusage(RUSAGE_SELF, &ru);
	return ru.ru_utime.tv_sec * 122 + ru.ru_utime.tv_usec / 8196;
}

/* Files, with Linux/SPARC's open flags. */

int t_open(const char *path, int flags, int mode)
{
	int f = flags & O_ACCMODE;

	if (flags & 0x8)
		f |= O_APPEND;
	if (flags & 0x200)
		f |= O_CREAT;
	if (flags & 0x400)
		f |= O_TRUNC;
	if (flags & 0x800)
		f |= O_EXCL;
	return open(path, f, mode);
}

/* The fields of struct stat that T reads: mode at 8, size at 20 and
 * modification time at 32. */
int t_stat(const char *path, char *block)
{
	struct stat st;
	uint16_t mode;
	uint32_t size, mtime;

	if (stat(path, &st) < 0)
		return -1;
	mode = st.st_mode;
	size = st.st_size;
	mtime = st.st_mtime;
	memcpy(block + 8, &mode, sizeof mode);
	memcpy(block + 20, &size, sizeof size);
	memcpy(block + 32, &mtime, sizeof mtime);
	return 0;
}

/*
 * ioctl(2). T declares the request as rep/extend, so it passes the address
 * of its SunOS/SPARC FIONREAD constant (written as two 16-bit halves,
 * 0x4004 and 0x667f, in unix_sparc.t) instead of the value.
 */
int t_ioctl(int fd, const uint16_t *request, void *arg)
{
	unsigned long req = ((uint32_t)request[0] << 16) | request[1];

	if (req == 0x4004667fu)
		req = FIONREAD;
	return ioctl(fd, req, arg);
}

/*
 * getwd(3): the current directory into buf, which holds MAXPATHLEN (1024)
 * bytes. On failure buf gets a message and the result is NULL.
 */
char *getwd(char *buf)
{
	if (getcwd(buf, 1024) == NULL) {
		snprintf(buf, 1024, "getwd: %s", strerror(errno));
		return NULL;
	}
	return buf;
}

/* Interval timers, with struct itimerval as four 32-bit words. */

static void itimer_from_t(struct itimerval *it, const int32_t *t)
{
	it->it_interval.tv_sec = t[0];
	it->it_interval.tv_usec = t[1];
	it->it_value.tv_sec = t[2];
	it->it_value.tv_usec = t[3];
}

static void itimer_to_t(int32_t *t, const struct itimerval *it)
{
	t[0] = it->it_interval.tv_sec;
	t[1] = it->it_interval.tv_usec;
	t[2] = it->it_value.tv_sec;
	t[3] = it->it_value.tv_usec;
}

int t_getitimer(int which, int32_t *value)
{
	struct itimerval it;

	if (getitimer(which, &it) < 0)
		return -1;
	itimer_to_t(value, &it);
	return 0;
}

int t_setitimer(int which, const int32_t *value, int32_t *ovalue)
{
	struct itimerval it, old;

	itimer_from_t(&it, value);
	if (setitimer(which, &it, &old) < 0)
		return -1;
	if (ovalue != NULL)
		itimer_to_t(ovalue, &old);
	return 0;
}

/*
 * Signals. T numbers them as Linux/SPARC (and SunOS) does, and its masks
 * are 32 bits, bit n-1 for signal n.
 */

enum { NSIG_T = 32 };

static const int linux_signal[NSIG_T] = {
	[1] = SIGHUP, [2] = SIGINT, [3] = SIGQUIT, [4] = SIGILL, [5] = SIGTRAP,
	[6] = SIGABRT, [7] = 0 /* SIGEMT */, [8] = SIGFPE, [9] = SIGKILL,
	[10] = SIGBUS, [11] = SIGSEGV, [12] = SIGSYS, [13] = SIGPIPE,
	[14] = SIGALRM, [15] = SIGTERM, [16] = SIGURG, [17] = SIGSTOP,
	[18] = SIGTSTP, [19] = SIGCONT, [20] = SIGCHLD, [21] = SIGTTIN,
	[22] = SIGTTOU, [23] = SIGIO, [24] = SIGXCPU, [25] = SIGXFSZ,
	[26] = SIGVTALRM, [27] = SIGPROF, [28] = SIGWINCH, [29] = SIGPWR,
	[30] = SIGUSR1, [31] = SIGUSR2,
};

static int t_signal(int sig)
{
	for (int i = 1; i < NSIG_T; i++)
		if (linux_signal[i] == sig)
			return i;
	return 0;
}

static void mask_from_t(sigset_t *set, uint32_t mask)
{
	sigemptyset(set);
	for (int i = 1; i < NSIG_T; i++)
		if (mask & (1u << (i - 1)) && linux_signal[i])
			sigaddset(set, linux_signal[i]);
}

static uint32_t mask_to_t(const sigset_t *set)
{
	uint32_t mask = 0;

	for (int i = 1; i < NSIG_T; i++)
		if (linux_signal[i] && sigismember(set, linux_signal[i]) == 1)
			mask |= 1u << (i - 1);
	return mask;
}

/* The T handler (interrupt_handler) of each signal, by T's number. */
static uint32_t t_handlers[NSIG_T];

static void t_sigtramp(int sig, siginfo_t *info, void *context)
{
	ucontext_t *uc = context;
	(void)info;

	/* regs[0..30] and then sp, as interrupt_dispatcher expects. */
	interrupt_handler(t_signal(sig), 0, &uc->uc_mcontext.regs[0]);
}

/* A Linux/SPARC struct sigaction: handler, flags (SA_RESTART is 2),
 * restorer and mask, all 32 bits. */
int t_rt_sigaction(int sig, const uint32_t *act, uint32_t *oact, int size)
{
	struct sigaction sa, old;
	uint32_t handler;
	(void)size;

	if (sig <= 0 || sig >= NSIG_T) {
		errno = EINVAL;
		return -1;
	}
	if (linux_signal[sig] == 0)
		return 0;
	handler = t_handlers[sig];
	if (act != NULL) {
		memset(&sa, 0, sizeof sa);
		mask_from_t(&sa.sa_mask, act[3]);
		sa.sa_flags = act[1] & 2 ? SA_RESTART : 0;
		if (act[0] > 1) {
			sa.sa_sigaction = t_sigtramp;
			sa.sa_flags |= SA_SIGINFO;
			t_handlers[sig] = act[0];
		} else
			sa.sa_handler = act[0] ? SIG_IGN : SIG_DFL;
	}
	if (sigaction(linux_signal[sig], act != NULL ? &sa : NULL, &old) < 0) {
		t_handlers[sig] = handler;
		return -1;
	}
	if (oact != NULL) {
		memset(oact, 0, 4 * sizeof *oact);
		oact[0] = old.sa_flags & SA_SIGINFO ? handler : old.sa_handler == SIG_IGN;
		oact[1] = old.sa_flags & SA_RESTART ? 2 : 0;
		oact[3] = mask_to_t(&old.sa_mask);
	}
	return 0;
}

/* HOW is Linux/SPARC's: SIG_BLOCK 1, SIG_UNBLOCK 2, SIG_SETMASK 4. */
int t_rt_sigprocmask(int how, const uint32_t *set, uint32_t *oset, int size)
{
	sigset_t s, old;
	(void)size;

	if (set != NULL)
		mask_from_t(&s, set[0]);
	how = how == 1 ? SIG_BLOCK : how == 2 ? SIG_UNBLOCK : SIG_SETMASK;
	if (sigprocmask(how, set != NULL ? &s : NULL, &old) < 0)
		return -1;
	if (oset != NULL) {
		oset[0] = mask_to_t(&old);
		oset[1] = 0;
	}
	return 0;
}
