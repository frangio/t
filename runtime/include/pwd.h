/*
 * SunOS 4 <pwd.h>, as the distribution's expand.c uses it; getpwnam is in
 * users.c.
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

struct passwd *getpwnam(const char *name);

#endif
