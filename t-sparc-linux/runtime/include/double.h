/*
 * Included before the distribution's C files. T passes them pointers to
 * the doubles in its flonums, which are only 4-byte aligned, and SPARC
 * loads an 8-byte aligned double in one instruction (ldd) that traps
 * otherwise. Make every double in them a 4-byte aligned one, which the
 * compiler loads a word at a time.
 */
#include <math.h>

typedef double __attribute__((aligned(4))) t_double;
#define double t_double
