/*
 * SunOS 4 <nlist.h>, which the distribution's sparcassist.c includes.
 */
#ifndef NLIST_H
#define NLIST_H

struct nlist {
	char *n_name;
	unsigned char n_type;
	char n_other;
	short n_desc;
	unsigned long n_value;
};

#define N_TEXT 4

#endif
