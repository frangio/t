{
  description = "T 3.1, Yale's Scheme dialect, running on modern machines";

  # Pinned to the revision whose clang and QEMU are in cache.nixos.org.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/619c39f6eac5d1ed6b8f073a9414baf7034b2356";

  outputs =
    { self, nixpkgs }:
    let
      # The only host this has been tested on.
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      packages = import ./nix { inherit pkgs; };
    in
    {
      packages.${system} = packages // {
        default = packages.t;
      };

      apps.${system}.default = {
        type = "app";
        program = "${packages.t}/bin/t";
      };

      checks.${system}.repl = packages.t.tests.repl;

      # `make -C runtime` works in this shell; see runtime/Makefile.
      devShells.${system}.default = pkgs.mkShellNoCC {
        packages = [
          packages.sparc-toolchain
          pkgs.gnumake
          pkgs.python3
          pkgs.qemu-user
        ];
        NEWLIB = packages.newlib;
        COMPILER_RT = packages.compiler-rt;
        XT = packages.xt;
      };
    };
}
