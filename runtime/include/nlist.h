/*
 * SunOS 4 <nlist.h>, as the distribution's sparcassist.c uses it.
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

int sunos_nlist(const char *file, void *nl);
#define nlist(file, nl) sunos_nlist((file), (nl))

#endif
