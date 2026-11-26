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

      # The last T 3.1 distribution, of February 1993, from Kranz's FTP area
      # at MIT as mirrored on the MIT CSAIL web server, or the Internet
      # Archive's copy of that: the SPARC binaries (edit 19) and the sources
      # they were built from (edit 18).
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

      # T's SPARC binary st, unmodified, running on NetBSD/sparc in QEMU
      # through NetBSD's SunOS binary compatibility. sunos.nix runs SunOS
      # itself, from Sun's CD, instead.
      sunos = import ./nix/sunos.nix { inherit pkgs; };
      netbsd = import ./nix/netbsd.nix { inherit pkgs; };
      st = pkgs.runCommand "st-3.1" { } ''
        gzip -dc ${sparc-tar} | tar -xOf - st > $out
      '';
      t-sunos = import ./nix/t-sunos.nix {
        inherit pkgs;
        sunos = netbsd;
        t = st;
      };

      # Where sources/comp/build/sparcbuild.t finds the sources and puts the
      # system.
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

      # The sources, patched for Linux, and tsystem, where the system goes.
      t-sources = pkgs.runCommand "t-sources-3.1" { } ''
        mkdir -p $out/sources $out/tsystem
        gzip -dc ${sources-tar} | tar -xf - -C $out/sources
        chmod -R u+w $out
        # Only the sources: the distribution also has them compiled.
        find $out/sources -type f ! -name '*.t' -delete
        patch -d $out/sources -p1 < ${./patches/sources.patch}
      '';

      # Steps 1 to 5 of sparcbuild.t, run by st on NetBSD: compile the
      # compiler's support files, then the system and Orbit, then link the
      # system without the compiler into tsystem/new.o, a T image.
      t-system = t-sunos.run {
        name = "t-system-3.1";
        inputs = [ t-sources ];
        env = sparcbuild-env;
        heap = 24000000;
        forms = [
          "(load '(build sparcbuild) orbit-env) (compile-support)"
          "(load '(build sparcbuild) orbit-env) (compile-sources) (link-t '(tsystem new))"
        ];
        # The sources compiled, each file next to its source, as t-image loads
        # them.
        install = ''
          cp -r sources $out
          mkdir $out/tsystem
          cp tsystem/new.o $out/tsystem
        '';
      };

      # An executable: a T image linked with the runtime, built with the
      # SPARC package set.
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

          # Only used to build.
          disallowedRequisites = [ sparc-tar st t-system ];

          env = {
            T_IMAGE = image;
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

      # The rest of sources/comp/build/sparcbuild.t: the system without the
      # compiler loads the compiled Orbit and suspends itself as the T image.
      t-new = link-t "t-new" "${t-system}/tsystem/new.o";
      t-image = pkgs.runCommand "t-image-3.1" sparcbuild-env ''
        cp -r ${t-system}/sources sources
        chmod -R u+w sources
        mkdir tsystem
        # From a relative path: the image records the path T started from.
        cp ${t-new}/t.elf new
        echo "((*value t-implementation-env 'load-and-suspend-system) '(tsystem t) t) (exit)" |
          ${pkgs.qemu-user}/bin/qemu-sparc new -h 24000000 > build.log 2>&1 ||
          { cat build.log; exit 1; }
        if grep '^\*\* Error' build.log; then exit 1; fi
        install -Dm644 tsystem/t.o build.log -t $out
      '';

      # t.elf: T, with its compiler, linked with the runtime.
      t-elf = (link-t "t-elf" "${t-image}/t.o").overrideAttrs (old: {
        disallowedRequisites = old.disallowedRequisites ++ [ t-new ];
      });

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
        install -m644 ${./tsystem/tfix19.t} $out/tfix19.t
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
        inherit t-system t-new t-image t-elf t emulator web-wasm web;
        default = t;
      };

      # Running SunOS programs in a build: T programs with t-sunos.run
      # (nix/t-sunos.nix), others with netbsd.run (nix/netbsd.nix) or, on
      # SunOS itself, sunos.run (nix/sunos.nix).
      legacyPackages.${system} = { inherit sunos netbsd t-sunos; };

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
        # Without the T image, whose build runs NetBSD: pass T_IMAGE to make.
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
