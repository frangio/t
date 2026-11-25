{
  description = "T 3.1, Yale's Scheme dialect, running on modern machines";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      sparc = import ./nix/sparc.nix { inherit pkgs; };

      # The SPARC binaries from MIT's archive of the T 3.1 distribution.
      sparc-tar = pkgs.fetchurl {
        url = "https://groups.csail.mit.edu/mac/ftpdir/t3.1/sparc.tar.Z";
        sha256 = "beefd3f71a61593bf513939fe30ffb045e778120fde558be7ef3dd9f7b156dba";
      };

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
          SPARC_TAR = sparc-tar;
          # The clang wrapper adds -rtlib=compiler-rt to compile-only commands too.
          NIX_CFLAGS_COMPILE = "-Wno-unused-command-line-argument";
        };

        installPhase = ''
          runHook preInstall
          install -Dm755 build/t.elf -t $out
          runHook postInstall
        '';
      };

      # Our SPARC Linux emulator, which runs t.elf natively.
      emulator = pkgs.rustPlatform.buildRustPackage {
        pname = "emulator";
        version = "0.1.0";
        src = ./emulator;
        cargoLock.lockFile = ./emulator/Cargo.lock;
      };

      # T: t.elf run under QEMU's SPARC user mode emulator, with T's
      # startup fixes in TSYSTEM.
      t = pkgs.writeShellScriptBin "t" ''
        export TSYSTEM=${./tsystem}
        exec ${pkgs.qemu-user}/bin/qemu-sparc ${t-elf}/t.elf "$@"
      '';
    in
    {
      packages.${system} = {
        inherit t-elf t emulator;
        default = t;
      };

      checks.${system} = {
        repl = pkgs.runCommand "t-test-repl" { } ''
          sh ${./tools/test-repl.sh} ${t}/bin/t
          touch $out
        '';

        repl-emulator = pkgs.runCommand "t-test-repl-emulator" { } ''
          TSYSTEM=${./tsystem} sh ${./tools/test-repl.sh} ${emulator}/bin/emulator ${t-elf}/t.elf
          touch $out
        '';
      };

      # The environment t.elf builds in, for `make` and `make check`, with
      # cargo for the emulator and a native C compiler to link it.
      devShells.${system}.default = t-elf.overrideAttrs (old: {
        nativeBuildInputs = old.nativeBuildInputs ++ [
          pkgs.qemu-user
          pkgs.cargo
          pkgs.rustc
          pkgs.stdenv.cc
        ];
      });
    };
}
