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
        # Fetches git dependencies at the revisions in Cargo.lock.
        cargoLock = {
          lockFile = ./emulator/Cargo.lock;
          allowBuiltinFetchGit = true;
        };
      };

      # The terminal widget for the web page.
      xterm = pkgs.fetchzip {
        url = "https://registry.npmjs.org/@xterm/xterm/-/xterm-6.0.0.tgz";
        hash = "sha256-zvXw/gCBNx2oHI7qQTVrFJs4ulvNdduRgk+c+RIgsoE=";
      };
      xterm-addon-fit = pkgs.fetchzip {
        url = "https://registry.npmjs.org/@xterm/addon-fit/-/addon-fit-0.11.0.tgz";
        hash = "sha256-W7UvELD7qWafLVdLSCK8/ijEgf8eltSqIf4u2ze8fhM=";
      };

      # The emulator compiled to WebAssembly, with its wasm-bindgen JS glue.
      # Its source is only the two crates, so edits to the page don't rebuild it.
      web-wasm = pkgs.stdenv.mkDerivation {
        pname = "t-web-wasm";
        version = "0.1.0";
        src = pkgs.lib.fileset.toSource {
          root = ./emulator;
          fileset = pkgs.lib.fileset.unions [
            ./emulator/Cargo.toml
            ./emulator/src
            ./emulator/web/Cargo.toml
            ./emulator/web/Cargo.lock
            ./emulator/web/src
          ];
        };
        cargoRoot = "web";
        cargoDeps = pkgs.rustPlatform.importCargoLock {
          lockFile = ./emulator/web/Cargo.lock;
          allowBuiltinFetchGit = true;
        };
        nativeBuildInputs = [
          pkgs.rustPlatform.cargoSetupHook
          pkgs.cargo
          pkgs.rustc
          pkgs.lld
          pkgs.wasm-bindgen-cli_0_2_121
        ];

        buildPhase = ''
          runHook preBuild
          cd web
          cargo build --release --frozen --target wasm32-unknown-unknown
          runHook postBuild
        '';

        installPhase = ''
          runHook preInstall
          wasm-bindgen --target web --no-typescript --out-dir $out \
            target/wasm32-unknown-unknown/release/t_web.wasm
          runHook postInstall
        '';
      };

      # T in a web page: the Wasm emulator, the page, and t.elf, as a
      # directory to serve.
      web = pkgs.runCommand "t-web-3.1" { } ''
        mkdir $out
        install -m644 -t $out ${web-wasm}/* ${t-elf}/t.elf \
          ${xterm}/css/xterm.css ${xterm}/lib/xterm.mjs ${xterm-addon-fit}/lib/addon-fit.mjs
        install -m644 ${./emulator/web/index.html} $out/index.html
        install -m644 ${./emulator/web/main.js} $out/main.js
        install -m644 ${./tsystem/tfix13.t} $out/tfix13.t
      '';

      # T: t.elf run under QEMU's SPARC user mode emulator, with T's
      # startup fixes in TSYSTEM.
      t = pkgs.writeShellScriptBin "t" ''
        export TSYSTEM=${./tsystem}
        exec ${pkgs.qemu-user}/bin/qemu-sparc ${t-elf}/t.elf "$@"
      '';
    in
    {
      packages.${system} = {
        inherit t-elf t emulator web-wasm web;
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
