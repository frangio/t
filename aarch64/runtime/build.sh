#!/bin/sh
# Link a T image for AArch64 (tsystem/a64new.o from a64build.t's
# link-system) with the runtime into a static Linux executable.
#
#   build.sh IMAGE SPARC_TAR OUT
#
# SPARC_TAR is sparc.tar.Z from the T 3.1 distribution, for Yale's
# expand.c. CC is an AArch64 Linux C compiler with a static libc, such as
# aarch64-unknown-linux-musl-gcc.
set -e
here=$(cd "$(dirname "$0")" && pwd)
image=$1 sparc_tar=$2 out=$3
: "${CC:=aarch64-unknown-linux-musl-gcc}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

python3 -I "$here/ta64.py" "$image" "$work/image.bin" "$work/image.S"
gzip -dc "$sparc_tar" | tar -xOf - expand.c > "$work/expand.c"

"$CC" -c -o "$work/image.o" "$work/image.S"
"$CC" -c -o "$work/start.o" "$here/start.S"
"$CC" -std=gnu11 -O2 -Wall -Wextra -Werror -c -o "$work/glue.o" "$here/glue.c"
# Yale's C, as it is.
"$CC" -std=gnu89 -O2 -w -include stdlib.h -include string.h -include ctype.h \
  -c -o "$work/expand.o" "$work/expand.c"
"$CC" -static -no-pie -Wl,--no-warn-rwx-segments -o "$out" \
  "$work/start.o" "$work/glue.o" "$work/expand.o" "$work/image.o" -lm
