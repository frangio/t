#!/bin/sh
# Compile T files for AArch64 with the AArch64 backend loaded into the
# SPARC T, run under qemu-sparc (or $RUNNER, such as the SPARC emulator).
#
#   cross.sh T_ELF SOURCES FORM...
#
# T_ELF is the SPARC t.elf (nix build .#t-elf), SOURCES a writable copy of
# the T sources (nix build .#t-system's sources), and each FORM is
# evaluated after the backend is loaded, as in
#   cross.sh t.elf sources "(compile-support)"
#   cross.sh t.elf sources "(a64-init)" "(comfile '(osys risckernel))"
set -e
here=$(cd "$(dirname "$0")/.." && pwd)
t_elf=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
src=$2; shift 2
work=$(dirname "$src")
mkdir -p "$work/a64" "$work/tsystem"
cp "$here"/sources/comp/*/*.t "$here"/build/xa64.t "$here"/build/a64build.t "$work/a64/"
cp "$here"/sources/sys/*.t "$src/sys/"
cp "$here"/sources/link/*.t "$src/link/"
cd "$work"
s=$(basename "$src")
export RISC=$s OSYS=$s/sys LINK=$s/link TSCHEME=$s/scheme \
  FRONT_END=$s/comp/front_end ORBIT_TOP=$s/comp/top TOP=$s/comp/top \
  BACK_END=$s/comp/back_end T3_PRIMOPS=$s/comp/primops \
  ASSEMBLER=$s/comp/assembler BUILD=$s/comp/build A64=a64 \
  TSYSTEM=${TSYSTEM:-tsystem}
log=$(mktemp)
trap 'rm -f "$log" "$log.rc"' EXIT
{
  {
    echo "(load '(a64 xa64) t-implementation-env)"
    echo "(load '(a64 a64build) orbit-env)"
    for form; do echo "$form"; done
    echo "(exit)"
  } | ${RUNNER:-qemu-sparc} "$t_elf" -h 32000000 || echo $? > "$log.rc"
} | tee "$log"
if [ -s "$log.rc" ]; then
  exit "$(cat "$log.rc")"
fi
if grep -q '^\*\* Error' "$log"; then
  exit 1
fi
