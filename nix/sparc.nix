# Nixpkgs cross-compiled for bare-metal 32-bit SPARC v8, with clang,
# compiler-rt and newlib. Packages built from this set run on SPARC.
{ pkgs }:
import pkgs.path {
  localSystem = pkgs.stdenv.buildPlatform;
  crossSystem = {
    config = "sparc-none-elf";
    libc = "newlib";
    useLLVM = true;
    linker = "bfd"; # lld has no 32-bit SPARC support
    gcc.cpu = "v8";
  };

  # compiler-rt builds for SPARC but does not list it in meta.platforms.
  config.allowUnsupportedSystem = true;

  overlays = [
    (final: prev: {
      # The default wrapper also brings libc++ and libunwind, which do not
      # build for SPARC. Nothing here is C++.
      llvmPackages = prev.llvmPackages // {
        clang = prev.llvmPackages.clangNoLibcxx;
      };

      newlib = prev.newlib.overrideAttrs (old: {
        # Only libc and libm: libgloss, the board support code, does not
        # build with clang for SPARC and nothing here uses it.
        buildFlags = [ "all-target-newlib" ];
        installTargets = [ "install-target-newlib" ];
        # Old-style C in newlib that clang rejects by default.
        env = (old.env or { }) // {
          NIX_CFLAGS_COMPILE = "-Wno-error=implicit-function-declaration -Wno-error=int-conversion";
        };
      });
    })
  ];
}
