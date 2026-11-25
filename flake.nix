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

      # The environment nix/t-elf.nix builds in, for `make` and `make check`.
      devShells.${system}.default = packages.t-elf.overrideAttrs (old: {
        nativeBuildInputs = old.nativeBuildInputs or [ ] ++ [ pkgs.qemu-user ];
      });
    };
}
