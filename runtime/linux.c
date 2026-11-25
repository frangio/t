#include "linux.h"

long linux_syscall(long n, long a, long b, long c, long d, long e)
{
	register long g1 __asm__("g1") = n;
	register long o0 __asm__("o0") = a;
	register long o1 __asm__("o1") = b;
	register long o2 __asm__("o2") = c;
	register long o3 __asm__("o3") = d;
	register long o4 __asm__("o4") = e;

	/* The kernel sets the carry flag on failure, with errno in %o0. */
	__asm__ volatile("ta 0x10\n\t"
			 "bcs,a 1f\n\t"
			 " sub %%g0, %%o0, %%o0\n"
			 "1:"
			 : "+r"(o0)
			 : "r"(g1), "r"(o1), "r"(o2), "r"(o3), "r"(o4)
			 : "memory", "cc");
	return o0;
}
