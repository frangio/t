{
  description = "T 3.1, Yale's Scheme dialect, running on modern machines";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      netbsd = import ./bootstrap/netbsd { inherit pkgs; };
      t-build = import ./bootstrap { inherit pkgs netbsd; };
      inherit (t-build)
        t-sunos
        t-system
        t-new
        t-image
        t-elf
        ;

      t = pkgs.writeShellScriptBin "t" ''
        export TSYSTEM=${./tsystem}
        exec ${pkgs.qemu-user}/bin/qemu-sparc ${t-elf}/t.elf "$@"
      '';

      emulator = pkgs.rustPlatform.buildRustPackage {
        pname = "emulator";
        version = "0.1.0";
        src = ./emulator;
        cargoLock = {
          lockFile = ./emulator/Cargo.lock;
          allowBuiltinFetchGit = true;
        };
      };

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

      xterm = pkgs.fetchzip {
        url = "https://registry.npmjs.org/@xterm/xterm/-/xterm-6.0.0.tgz";
        hash = "sha256-zvXw/gCBNx2oHI7qQTVrFJs4ulvNdduRgk+c+RIgsoE=";
      };
      xterm-addon-fit = pkgs.fetchzip {
        url = "https://registry.npmjs.org/@xterm/addon-fit/-/addon-fit-0.11.0.tgz";
        hash = "sha256-W7UvELD7qWafLVdLSCK8/ijEgf8eltSqIf4u2ze8fhM=";
      };

      web = pkgs.runCommand "t-web-3.1" { } ''
        mkdir $out
        install -m644 -t $out ${web-wasm}/* ${t-elf}/t.elf \
          ${xterm}/css/xterm.css ${xterm}/lib/xterm.mjs ${xterm-addon-fit}/lib/addon-fit.mjs
        install -m644 ${./emulator/web/index.html} $out/index.html
        install -m644 ${./emulator/web/main.js} $out/main.js
        install -m644 ${./tsystem/tfix19.t} $out/tfix19.t
      '';
    in
    {
      packages.${system} = {
        inherit t-system t-new t-image t-elf t emulator web-wasm web;
        default = t;
      };

      legacyPackages.${system} = { inherit netbsd t-sunos; };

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

      devShells.${system}.default = t-elf.overrideAttrs (old: {
        # Omit T_IMAGE so `nix develop` does not trigger the NetBSD bootstrap build.
        env = removeAttrs old.env [ "T_IMAGE" ];
        nativeBuildInputs = old.nativeBuildInputs ++ [
          pkgs.qemu-user
          pkgs.cargo
          pkgs.rustc
          pkgs.stdenv.cc
        ];
      });
    };
}
