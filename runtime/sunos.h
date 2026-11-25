/*
 * The C functions T calls by name whose SunOS versions differ from
 * newlib's: in their data layouts or their behavior. Everything here is
 * named sunos_*; tools/omagic.py links the T image's references (by their
 * SunOS names) to these and to ordinary newlib functions.
 */
#ifndef SUNOS_H
#define SUNOS_H

#include <stddef.h>

/* errno and its messages (Linux/SPARC uses SunOS numbers). */
extern int sunos_errno;
enum { SUNOS_EINVAL = 22, SUNOS_ENOSYS = 90 };
extern const char *const sunos_sys_errlist[];

int sunos_sscanf(const char *s, const char *format, ...);

/* System calls whose arguments or results differ from newlib's. */
int sunos_stat(const char *path, void *buf);
int sunos_ioctl(int fd, const unsigned long *request, void *arg);
char *sunos_getwd(char *buf);

struct sunos_sigvec;
int sunos_sigvec(int sig, const struct sunos_sigvec *nsv, struct sunos_sigvec *osv);
int sunos_sigblock(int mask);
int sunos_sigsetmask(int mask);
/* struct itimerval has Linux/SPARC's layout. */
int sunos_getitimer(int which, void *value);
int sunos_setitimer(int which, const void *value, void *ovalue);

struct sunos_passwd;
char *sunos_getlogin(void);
struct sunos_passwd *sunos_getpwnam(const char *name);

/* Not supported; see unsupported.c. */
int sunos_nlist(const char *file, void *nl);
int sunos_system(const char *command);

#endif
