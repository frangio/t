# A C toolchain for freestanding 32-bit SPARC v8 code, as sparc-elf-* tools:
#
#   sparc-elf-cc       clang from the binary cache, targeting SPARC v8
#   sparc-elf-ld etc.  GNU binutils built for sparc-none-elf
#
# clang is used because it is a cross compiler out of the box; a SPARC gcc
# would have to be built from source. LLVM's linker has no 32-bit SPARC
# support, so linking uses GNU ld.
{
  pkgs,
  lib,
  runCommand,
  llvmPackages,
}:
let
  binutils =
    (import pkgs.path {
      localSystem = pkgs.stdenv.buildPlatform;
      crossSystem = {
        config = "sparc-none-elf";
        libc = "newlib";
      };
    }).buildPackages.binutils-unwrapped;

  clang = llvmPackages.clang-unwrapped;

  # -nostdlibinc keeps the build machine's /usr/include out; headers come
  # only from clang itself and from whatever -isystem the caller passes.
  cflags = "--target=sparc-unknown-none-elf -mcpu=v8 -nostdlibinc";

  tools = [ "ar" "as" "ld" "nm" "objcopy" "objdump" "ranlib" "readelf" "strip" ];
in
runCommand "sparc-toolchain"
  {
    passthru = { inherit binutils clang cflags; };
  }
  ''
    mkdir -p $out/bin
    cat > $out/bin/sparc-elf-cc <<EOF
    #!/bin/sh
    exec ${clang}/bin/clang ${cflags} "\$@"
    EOF
    chmod +x $out/bin/sparc-elf-cc
    ${lib.concatMapStringsSep "\n" (
      tool: "ln -s ${binutils}/bin/sparc-none-elf-${tool} $out/bin/sparc-elf-${tool}"
    ) tools}
  ''
