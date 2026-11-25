{
  description = "T 3.1, Yale's Scheme dialect, running on modern machines";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs =
    { self, nixpkgs }:
    let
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
