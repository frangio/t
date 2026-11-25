{
  description = "T 3.1, Yale's Scheme dialect, running on modern machines";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      sparc = import ./nix/sparc.nix { inherit pkgs; };
      t3-1 = pkgs.callPackage ./nix/t3.1.nix { };

      # t.elf: the SPARC T executable (xt) linked with the runtime, built
      # with the SPARC package set.
      t-elf = sparc.stdenv.mkDerivation {
        pname = "t-elf";
        version = "3.1";

        src = pkgs.lib.fileset.toSource {
          root = ./.;
          fileset = pkgs.lib.fileset.unions [ ./Makefile ./runtime ./tools ];
        };

        nativeBuildInputs = [ pkgs.python3 ];

        env = {
          SPARC_TAR = t3-1.files."sparc.tar.Z";
          # The clang wrapper adds -rtlib=compiler-rt to compile-only commands too.
          NIX_CFLAGS_COMPILE = "-Wno-unused-command-line-argument";
        };

        installPhase = ''
          runHook preInstall
          install -Dm755 build/t.elf -t $out
          runHook postInstall
        '';
      };

      # T: t.elf run under QEMU's SPARC user mode emulator.
      t = pkgs.writeShellScriptBin "t" ''
        exec ${pkgs.qemu-user}/bin/qemu-sparc ${t-elf}/t.elf "$@"
      '';
    in
    {
      packages.${system} = {
        inherit t-elf t;
        t3-1-dist = t3-1.dist;
        default = t;
      };

      apps.${system}.default = {
        type = "app";
        program = "${t}/bin/t";
      };

      checks.${system}.repl = pkgs.runCommand "t-test-repl" { } ''
        sh ${./tools/test-repl.sh} ${t}/bin/t
        touch $out
      '';

      # The environment t.elf builds in, for `make` and `make check`.
      devShells.${system}.default = t-elf.overrideAttrs (old: {
        nativeBuildInputs = old.nativeBuildInputs ++ [ pkgs.qemu-user ];
      });
    };
}
