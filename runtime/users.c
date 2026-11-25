/*
 * Users. There is no user database: the only user is the one running T,
 * named by $USER, with home directory $HOME. T uses these for ~ and
 * ~user in file names.
 */
#include <stdlib.h>
#include <string.h>

#include "sunos.h"

/* SunOS 4 <pwd.h>. */
struct sunos_passwd {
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

char *sunos_getlogin(void)
{
	return getenv("USER");
}

struct sunos_passwd *sunos_getpwnam(const char *name)
{
	static struct sunos_passwd entry;
	char *user = getenv("USER");
	char *home = getenv("HOME");

	if (user == NULL || home == NULL || strcmp(name, user) != 0)
		return NULL;
	entry = (struct sunos_passwd){
		.pw_name = user,
		.pw_passwd = "",
		.pw_age = "",
		.pw_comment = "",
		.pw_gecos = "",
		.pw_dir = home,
		.pw_shell = "/bin/sh",
	};
	return &entry;
}
