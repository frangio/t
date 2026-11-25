/*
 * The parts of SunOS <stdio.h> that were compiled into xt.
 *
 * Most of xt's I/O goes through read and write, and its printf and sprintf
 * calls are served by newlib's. Two things differ: getchar() is a macro
 * that reads SunOS FILE fields directly, and SunOS scanf spelled some
 * conversions differently from C99.
 */
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include "sunos.h"

/*
 * stdin, stdout and stderr. A count of zero sends every getchar() to
 * sunos_filbuf, so these need no buffers of their own.
 */
struct sunos_iobuf sunos_iob[3] = {
	{ .file = 0 },
	{ .file = 1 },
	{ .file = 2 },
};

enum { SUNOS_IOEOF = 020, SUNOS_IOERR = 040 };

/*
 * _filbuf(3): refill f and return its next character, or EOF with the
 * flag that SunOS's feof() or ferror() macros test.
 */
int sunos_filbuf(struct sunos_iobuf *f)
{
	unsigned char c;

	f->cnt = 0;
	switch (read(f->file, &c, 1)) {
	case 1:
		return c;
	case 0:
		f->flag |= SUNOS_IOEOF;
		return EOF;
	default:
		f->flag |= SUNOS_IOERR;
		return EOF;
	}
}

/*
 * Rewrite a SunOS scanf format in C99 terms: SunOS took %D, %O, %X, %E,
 * %F and %G to mean the long or double variants (%ld, %lf, ...). T uses
 * %F to read a double. Returns 0, or -1 if out is too small.
 */
static int translate_format(const char *in, char *out, size_t size)
{
	size_t n = 0;
	int in_conversion = 0;

	for (; *in != '\0'; in++) {
		char c = *in;

		if (n + 2 >= size)
			return -1;
		if (in_conversion && strchr("DOXEFG", c) != NULL) {
			out[n++] = 'l';
			c += 'a' - 'A';
		}
		out[n++] = c;
		if (!in_conversion)
			in_conversion = c == '%';
		else if (c != '*' && (c < '0' || c > '9'))
			in_conversion = 0;
	}
	out[n] = '\0';
	return 0;
}

int sunos_sscanf(const char *s, const char *format, ...)
{
	char c99_format[256];
	va_list ap;

	if (translate_format(format, c99_format, sizeof c99_format) < 0)
		return EOF;
	va_start(ap, format);
	int result = vsscanf(s, c99_format, ap);
	va_end(ap);
	return result;
}
