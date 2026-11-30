{
  description = "T 3.1, Yale's Scheme dialect, running on modern machines";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs =
    { self, nixpkgs }:
    let
      forSystems = nixpkgs.lib.genAttrs [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];

      perSystem = forSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          inherit (pkgs.stdenv.hostPlatform) isLinux;

          # The February 1993 T 3.1 distribution (SunOS/SPARC binaries and RISC sources).
          t31 = pkgs.fetchurl {
            urls = [
              "https://people.csail.mit.edu/riastradh/t3.1-cag.tar"
              "https://web.archive.org/web/2006id_/http://people.csail.mit.edu:80/riastradh/t3.1-cag.tar"
            ];
            sha256 = "bba69ff02481c1cb5f6dd5d9a5129156c41486aba2713c1ce5f02ab82aa9bd23";
          };
          t31-file =
            file:
            pkgs.runCommand file { } ''
              tar -xOf ${t31} t3.1/${file} > $out
            '';
          sparc-tar = t31-file "sparc.tar.Z";
          sources-tar = t31-file "risc_sources.tar.Z";

          sparc-emulator = pkgs.rustPlatform.buildRustPackage {
            pname = "sparc-emulator";
            version = "0.1.0";
            src = ./sparc-emulator;
            cargoLock = {
              lockFile = ./sparc-emulator/Cargo.lock;
              allowBuiltinFetchGit = true;
            };
          };

          t-sparc-sunos = import ./t-sparc-sunos { inherit pkgs sparc-tar; };
          t-sparc-linux = import ./t-sparc-linux {
            inherit
              pkgs
              sparc-tar
              sources-tar
              t-sparc-sunos
              ;
            runner =
              if isLinux then
                "${pkgs.qemu-user}/bin/qemu-sparc"
              else
                "${sparc-emulator}/bin/sparc-emulator";
          };
          inherit (t-sparc-linux)
            t-system
            t-new
            t-image
            t-elf
            t
            ;

          web-wasm = pkgs.stdenv.mkDerivation {
            pname = "t-web-wasm";
            version = "0.1.0";
            src = pkgs.lib.fileset.toSource {
              root = ./sparc-emulator;
              fileset = pkgs.lib.fileset.unions [
                ./sparc-emulator/Cargo.toml
                ./sparc-emulator/src
                ./sparc-emulator/web/Cargo.toml
                ./sparc-emulator/web/Cargo.lock
                ./sparc-emulator/web/src
              ];
            };
            cargoRoot = "web";
            cargoDeps = pkgs.rustPlatform.importCargoLock {
              lockFile = ./sparc-emulator/web/Cargo.lock;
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
            install -m644 ${./sparc-emulator/web/index.html} $out/index.html
            install -m644 ${./sparc-emulator/web/main.js} $out/main.js
          '';
        in
        {
          packages = {
            inherit t-system t-new t-image t-elf t sparc-emulator web-wasm web;
            default = t;
          };

          legacyPackages = {
            inherit (t-sparc-sunos) netbsd;
            inherit t-sparc-sunos t-sparc-linux;
          };

          checks = {
            repl = pkgs.runCommand "t-test-repl" { } ''
              sh ${./tools/test-repl.sh} ${t}/bin/t
              touch $out
            '';
          }
          // pkgs.lib.optionalAttrs isLinux {
            repl-sparc-emulator = pkgs.runCommand "t-test-repl-sparc-emulator" { } ''
              sh ${./tools/test-repl.sh} ${sparc-emulator}/bin/sparc-emulator ${t-elf}/t.elf
              touch $out
            '';
          };

          devShells.default = t-elf.overrideAttrs (old: {
            # Omit T_IMAGE so `nix develop` does not trigger the NetBSD bootstrap build.
            env = removeAttrs old.env [ "T_IMAGE" ];
            nativeBuildInputs =
              old.nativeBuildInputs
              ++ pkgs.lib.optionals isLinux [ pkgs.qemu-user ]
              ++ [
                pkgs.cargo
                pkgs.rustc
                pkgs.stdenv.cc
              ];
          });
        }
      );
    in
    {
      packages = builtins.mapAttrs (_: s: s.packages) perSystem;
      legacyPackages = builtins.mapAttrs (_: s: s.legacyPackages) perSystem;
      checks = builtins.mapAttrs (_: s: s.checks) perSystem;
      devShells = builtins.mapAttrs (_: s: s.devShells) perSystem;
    };
}
