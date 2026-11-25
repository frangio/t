/*
 * The SunOS <ctype.h> table. xt's isalpha() and friends are macros that
 * index it directly as (_ctype_ + 1)[c], so the layout and bit values are
 * fixed: entry 0 is for EOF, and only ASCII characters have classes.
 */
#include "sunos.h"

enum {
	U = 0001, /* upper case */
	L = 0002, /* lower case */
	N = 0004, /* digit */
	S = 0010, /* white space */
	P = 0020, /* punctuation */
	C = 0040, /* control */
	X = 0100, /* hexadecimal digit */
	B = 0200, /* blank */
};

const unsigned char sunos_ctype[1 + 256] = {
	[1 + 0x00 ... 1 + 0x08] = C,
	[1 + '\t' ... 1 + '\r'] = C | S,
	[1 + 0x0e ... 1 + 0x1f] = C,
	[1 + ' '] = S | B,
	[1 + '!' ... 1 + '/'] = P,
	[1 + '0' ... 1 + '9'] = N,
	[1 + ':' ... 1 + '@'] = P,
	[1 + 'A' ... 1 + 'F'] = U | X,
	[1 + 'G' ... 1 + 'Z'] = U,
	[1 + '[' ... 1 + '`'] = P,
	[1 + 'a' ... 1 + 'f'] = L | X,
	[1 + 'g' ... 1 + 'z'] = L,
	[1 + '{' ... 1 + '~'] = P,
	[1 + 0x7f] = C,
};
