#!/bin/sh
# Rebuild T from its sources on SunOS, as sources/comp/build/sparcbuild.t
# describes: compile the system and Orbit with Yale's xt, link a T without
# the compiler (new), and have it load Orbit and suspend itself as t.o.
#
# Runs in a directory with sources/ and tsystem/, which holds xt and the C
# and assembly files the distribution links T with (see tsystem/linkt).
set -e
RISC=sources OSYS=sources/sys LINK=sources/link TSCHEME=sources/scheme
FRONT_END=sources/comp/front_end ORBIT_TOP=sources/comp/top TOP=sources/comp/top
BACK_END=sources/comp/back_end T3_PRIMOPS=sources/comp/primops
ASSEMBLER=sources/comp/assembler BUILD=sources/comp/build TSYSTEM=tsystem
export RISC OSYS LINK TSCHEME FRONT_END ORBIT_TOP TOP BACK_END T3_PRIMOPS \
	ASSEMBLER BUILD TSYSTEM

(cd tsystem && cc -c sparcassist.c expand.c float.c && as -o sparc_start_t.o sparc_start_t.s)

# Run the T command after $1 on the forms in $1, adding its output to
# build.log; fail if T reports an error.
t() {
	forms=$1; shift
	echo "$forms (exit)" | "$@" > step.log 2>&1 || { cat step.log; exit 1; }
	cat step.log >> build.log
	if grep '^\*\* Error' step.log; then exit 1; fi
}

t "(load '(build sparcbuild) orbit-env) (compile-support)" tsystem/xt -h 16000000
t "(load '(build sparcbuild) orbit-env) (compile-sources) (link-t '(tsystem new))" \
	tsystem/xt -h 24000000
(cd tsystem && sh linkt new.o new)
t "((*value t-implementation-env 'load-and-suspend-system) '(tsystem t) t)" \
	tsystem/new -h 24000000
ls -l tsystem/t.o
