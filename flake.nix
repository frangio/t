{
  description = "T 3.1, Yale's Scheme dialect, running on modern machines";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      sparc = import ./nix/sparc.nix { inherit pkgs; };
      binutils-aout = import ./nix/binutils-aout.nix { inherit pkgs; };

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

      netbsd = import ./nix/netbsd.nix { inherit pkgs; };
      # Prebuilt SunOS/SPARC T executable from the distribution, used to bootstrap.
      st = pkgs.runCommand "st-3.1" { } ''
        gzip -dc ${sparc-tar} | tar -xOf - st > $out
      '';
      t-sunos = import ./nix/t-sunos.nix {
        inherit pkgs netbsd;
        t = st;
      };

      # Logical directory mappings expected by sparcbuild.t.
      sparcbuild-env = {
        RISC = "sources";
        OSYS = "sources/sys";
        LINK = "sources/link";
        TSCHEME = "sources/scheme";
        FRONT_END = "sources/comp/front_end";
        ORBIT_TOP = "sources/comp/top";
        TOP = "sources/comp/top";
        BACK_END = "sources/comp/back_end";
        T3_PRIMOPS = "sources/comp/primops";
        ASSEMBLER = "sources/comp/assembler";
        BUILD = "sources/comp/build";
        TSYSTEM = "tsystem";
      };

      t-sources = pkgs.runCommand "t-sources-3.1" { } ''
        mkdir -p $out/sources $out/tsystem
        gzip -dc ${sources-tar} | tar -xf - -C $out/sources
        chmod -R u+w $out
        # Strip precompiled objects shipped in the archive so everything builds from source.
        find $out/sources -type f ! -name '*.t' -delete
        patch -d $out/sources -p1 < ${./patches/sources.patch}
      '';

      # Bootstrap stage 1: using the original SunOS binary under NetBSD, compile
      # the patched T and Orbit sources and link a base system image (new.o)
      # without the compiler.
      t-system = t-sunos.run {
        name = "t-system-3.1";
        inputs = [ t-sources ];
        env = sparcbuild-env;
        heap = 24000000;
        forms = [
          "(load '(build sparcbuild) orbit-env) (compile-support)"
          "(load '(build sparcbuild) orbit-env) (compile-sources) (link-t '(tsystem new))"
        ];
        install = ''
          cp -r sources $out
          mkdir $out/tsystem
          cp tsystem/new.o $out/tsystem
        '';
      };

      # Links a SunOS a.out T heap image with the SPARC Linux runtime into an ELF binary.
      link-t =
        pname: image:
        sparc.stdenv.mkDerivation {
          inherit pname;
          version = "3.1";

          src = pkgs.lib.fileset.toSource {
            root = ./.;
            fileset = pkgs.lib.fileset.unions [ ./Makefile ./runtime ];
          };

          nativeBuildInputs = [ binutils-aout ];

          disallowedRequisites = [ sparc-tar st t-system ];

          env = {
            T_IMAGE = image;
            SPARC_TAR = sparc-tar;
            # Nixpkgs's Clang wrapper passes -rtlib=compiler-rt even for -c compiles.
            NIX_CFLAGS_COMPILE = "-Wno-unused-command-line-argument";
          };

          installPhase = ''
            runHook preInstall
            install -Dm755 build/t.elf -t $out
            runHook postInstall
          '';
        };

      # Bootstrap stage 2: because the compiled system targets Linux rather than
      # SunOS, link new.o with the Linux runtime first, then run it under
      # qemu-sparc to load the compiled Orbit compiler and suspend the full image (t.o).
      t-new = link-t "t-new" "${t-system}/tsystem/new.o";
      t-image = pkgs.runCommand "t-image-3.1" sparcbuild-env ''
        cp -r ${t-system}/sources sources
        chmod -R u+w sources
        mkdir tsystem
        # Run from a relative path: T records argv[0] in the suspended image.
        cp ${t-new}/t.elf new
        echo "((*value t-implementation-env 'load-and-suspend-system) '(tsystem t) t) (exit)" |
          ${pkgs.qemu-user}/bin/qemu-sparc new -h 24000000 > build.log 2>&1 ||
          { cat build.log; exit 1; }
        if grep '^\*\* Error' build.log; then exit 1; fi
        install -Dm644 tsystem/t.o build.log -t $out
      '';

      t-elf = (link-t "t-elf" "${t-image}/t.o").overrideAttrs (old: {
        disallowedRequisites = old.disallowedRequisites ++ [ t-new ];
      });

      emulator = pkgs.rustPlatform.buildRustPackage {
        pname = "emulator";
        version = "0.1.0";
        src = ./emulator;
        cargoLock = {
          lockFile = ./emulator/Cargo.lock;
          allowBuiltinFetchGit = true;
        };
      };

      xterm = pkgs.fetchzip {
        url = "https://registry.npmjs.org/@xterm/xterm/-/xterm-6.0.0.tgz";
        hash = "sha256-zvXw/gCBNx2oHI7qQTVrFJs4ulvNdduRgk+c+RIgsoE=";
      };
      xterm-addon-fit = pkgs.fetchzip {
        url = "https://registry.npmjs.org/@xterm/addon-fit/-/addon-fit-0.11.0.tgz";
        hash = "sha256-W7UvELD7qWafLVdLSCK8/ijEgf8eltSqIf4u2ze8fhM=";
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

      web = pkgs.runCommand "t-web-3.1" { } ''
        mkdir $out
        install -m644 -t $out ${web-wasm}/* ${t-elf}/t.elf \
          ${xterm}/css/xterm.css ${xterm}/lib/xterm.mjs ${xterm-addon-fit}/lib/addon-fit.mjs
        install -m644 ${./emulator/web/index.html} $out/index.html
        install -m644 ${./emulator/web/main.js} $out/main.js
        install -m644 ${./tsystem/tfix19.t} $out/tfix19.t
      '';

      t = pkgs.writeShellScriptBin "t" ''
        export TSYSTEM=${./tsystem}
        exec ${pkgs.qemu-user}/bin/qemu-sparc ${t-elf}/t.elf "$@"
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
