/*
 * sscanf as T calls it: SunOS scanf spelled some conversions differently
 * from C99.
 */
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include "sunos.h"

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
