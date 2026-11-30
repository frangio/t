# Cross-compilation package set targeting 32-bit SPARC v8.
{ pkgs }:
import pkgs.path {
  localSystem = pkgs.stdenv.buildPlatform;
  crossSystem = {
    config = "sparc-none-elf";
    libc = "newlib";
    useLLVM = true;
    linker = "bfd"; # lld does not support 32-bit SPARC
    gcc.cpu = "v8";
  };

  # compiler-rt omits SPARC from meta.platforms.
  config.allowUnsupportedSystem = true;

  overlays = [
    (
      final: prev:
      prev.lib.optionalAttrs prev.stdenv.targetPlatform.isSparc {
        # Avoid pulling in libc++ and libunwind, which do not build for sparc-none-elf.
        llvmPackages = prev.llvmPackages // {
          clang = prev.llvmPackages.clangNoLibcxx;
        };

        newlib = prev.newlib.overrideAttrs (old: {
          # Skip libgloss, which fails to build with Clang for SPARC.
          buildFlags = [ "all-target-newlib" ];
          installTargets = [ "install-target-newlib" ];
          env = (old.env or { }) // {
            NIX_CFLAGS_COMPILE = "-Wno-error=implicit-function-declaration -Wno-error=int-conversion";
          };
        });
      }
    )
  ];
}
