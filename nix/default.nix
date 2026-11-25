# Every package the flake builds. Each one gets the others by name.
{ pkgs }:
let
  callPackage = pkgs.lib.callPackageWith (pkgs // packages);
  t3-1 = callPackage ./t3.1.nix { };

  packages = {
    # Compiler, assembler and linker for 32-bit SPARC v8 (sparc-elf-*).
    sparc-toolchain = callPackage ./sparc-toolchain.nix { };

    # The C library and compiler support library the runtime links against.
    newlib = callPackage ./newlib.nix { };
    compiler-rt = callPackage ./compiler-rt.nix { };

    # The T 3.1 distribution as published by MIT, and the SPARC
    # executable from it, unpacked and ready to link.
    t3-1-dist = t3-1.dist;
    xt = callPackage ./xt.nix { t3-1-files = t3-1.files; };

    # T itself: xt linked with the runtime, run under qemu-sparc.
    t = callPackage ./t.nix { };
  };
in
packages
