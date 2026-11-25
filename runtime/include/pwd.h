/*
 * SunOS 4 <pwd.h>, as the distribution's expand.c uses it. users.c
 * defines the same structure as struct sunos_passwd.
 */
#ifndef PWD_H
#define PWD_H

struct passwd {
	char *pw_name;
	char *pw_passwd;
	int pw_uid;
	int pw_gid;
	char *pw_age;
	char *pw_comment;
	char *pw_gecos;
	char *pw_dir;
	char *pw_shell;
};

struct passwd *sunos_getpwnam(const char *name);
#define getpwnam(name) sunos_getpwnam(name)

#endif
