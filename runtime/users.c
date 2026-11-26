/*
 * Users. There is no user database: the only user is the one running T,
 * named by $USER, with home directory $HOME. expand.c uses getpwnam for
 * ~user in file names, and T's USER-NAME calls getlogin.
 */
#include <stdlib.h>
#include <string.h>

#include "include/pwd.h"

char *getlogin(void)
{
	return getenv("USER");
}

struct passwd *getpwnam(const char *name)
{
	static struct passwd entry;
	char *user = getenv("USER");
	char *home = getenv("HOME");

	if (user == NULL || home == NULL || strcmp(name, user) != 0)
		return NULL;
	entry = (struct passwd){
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
