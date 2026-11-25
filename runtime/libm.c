/*
 * Sun's libm, still linked into xt, keeps the IEEE rounding direction and
 * the accrued exceptions in these libc variables.
 */
#include "sunos.h"

int sunos_fp_direction;
int sunos_fp_accrued_exceptions;
