#!/bin/sh
# Compile T from its sources on SunOS with Yale's binary, as steps 1 to 5 of
# sources/comp/build/sparcbuild.t describe: the compiler's support files,
# then the system and Orbit, then link the system without the compiler
# into tsystem/new.o, a T image. The rest of sparcbuild.t, which runs that
# image to load Orbit and suspend itself, happens on Linux (flake.nix).
#
# Runs in a directory with sources/ and tsystem/xt, the distribution's
# sparc/st.
set -e
RISC=sources OSYS=sources/sys LINK=sources/link TSCHEME=sources/scheme
FRONT_END=sources/comp/front_end ORBIT_TOP=sources/comp/top TOP=sources/comp/top
BACK_END=sources/comp/back_end T3_PRIMOPS=sources/comp/primops
ASSEMBLER=sources/comp/assembler BUILD=sources/comp/build TSYSTEM=tsystem
export RISC OSYS LINK TSCHEME FRONT_END ORBIT_TOP TOP BACK_END T3_PRIMOPS \
	ASSEMBLER BUILD TSYSTEM

# Run xt on the forms in $1 with heaps of $2 bytes, adding its output to
# build.log; fail if T reports an error.
t() {
	echo "$1 (exit)" | tsystem/xt -h $2 > step.log 2>&1 || { cat step.log; exit 1; }
	cat step.log >> build.log
	if grep '^\*\* Error' step.log; then exit 1; fi
}

t "(load '(build sparcbuild) orbit-env) (compile-support)" 16000000
t "(load '(build sparcbuild) orbit-env) (compile-sources) (link-t '(tsystem new))" 24000000
ls -l tsystem/new.o
