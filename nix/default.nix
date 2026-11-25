# Every package the flake builds. Each one gets the others by name.
{ pkgs }:
let
  sparc = import ./sparc.nix { inherit pkgs; };
  callPackage = pkgs.lib.callPackageWith (pkgs // packages);
  t3-1 = callPackage ./t3.1.nix { };

  packages = {
    t3-1-dist = t3-1.dist;
    xt = callPackage ./xt.nix { t3-1-files = t3-1.files; };
    t-elf = sparc.callPackage ./t-elf.nix { inherit (packages) xt; };
    t = callPackage ./t.nix { };
  };
in
packages
