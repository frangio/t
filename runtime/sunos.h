/*
 * The parts of the SunOS 4 C library that xt was compiled against and that
 * differ from newlib: data layouts xt reads directly, and functions whose
 * SunOS behavior newlib does not have. Everything here is named sunos_*;
 * runtime/link.c maps xt's imports (by their SunOS names) onto these and
 * onto ordinary newlib functions.
 */
#ifndef SUNOS_H
#define SUNOS_H

#include <stddef.h>

/* errno, which xt reads as a plain global (Linux/SPARC uses SunOS numbers). */
extern int sunos_errno;
extern const char *const sunos_sys_errlist[];

/* <ctype.h>: the classification table xt's isalpha() and friends index. */
extern const unsigned char sunos_ctype[1 + 256];

/* <stdio.h>: FILE as seen by xt's getchar() macro, and its refill hook. */
struct sunos_iobuf {
	int cnt;
	unsigned char *ptr;
	unsigned char *base;
	int bufsiz;
	short flag;
	char file;
};
extern struct sunos_iobuf sunos_iob[3];
int sunos_filbuf(struct sunos_iobuf *f);
int sunos_sscanf(const char *s, const char *format, ...);

/* System calls whose arguments or results differ from newlib's. */
int sunos_stat(const char *path, void *buf);
int sunos_ioctl(int fd, unsigned long request, void *arg);
char *sunos_getwd(char *buf);

/* Signals and interval timers. */
struct sunos_sigvec;
struct sunos_itimerval;
int sunos_sigvec(int sig, const struct sunos_sigvec *nsv, struct sunos_sigvec *osv);
int sunos_sigblock(int mask);
int sunos_sigsetmask(int mask);
int sunos_getitimer(int which, struct sunos_itimerval *value);
int sunos_setitimer(int which, const struct sunos_itimerval *value,
		    struct sunos_itimerval *ovalue);

/* Users. */
struct sunos_passwd;
char *sunos_getlogin(void);
struct sunos_passwd *sunos_getpwnam(const char *name);

/* Not supported; see unsupported.c. */
int sunos_nlist(const char *file, void *nl);
int sunos_system(const char *command);

/* State that Sun's libm, still inside xt, keeps in libc. */
extern int sunos_fp_direction;
extern int sunos_fp_accrued_exceptions;

/* Integer arithmetic routines (arith.S). */
int sunos_mul(int, int) __asm__(".mul");
int sunos_div(int, int) __asm__(".div");
int sunos_rem(int, int) __asm__(".rem");

#endif
