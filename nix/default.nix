# Every package the flake builds. Each one gets the others by name.
{ pkgs }:
let
  callPackage = pkgs.lib.callPackageWith (pkgs // packages);
  t3-1 = callPackage ./t3.1.nix { };

  packages = {
    sparc-toolchain = callPackage ./sparc-toolchain.nix { };
    newlib = callPackage ./newlib.nix { };
    compiler-rt = callPackage ./compiler-rt.nix { };
    t3-1-dist = t3-1.dist;
    xt = callPackage ./xt.nix { t3-1-files = t3-1.files; };
    t = callPackage ./t.nix { };
  };
in
packages
