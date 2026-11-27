# T 3.1 rebuilt from source for 32-bit SPARC Linux (`t.elf`), runnable directly
# under qemu-sparc (`t` for interactive/CLI use, `run` for Nix derivations).
{
  pkgs,
  sparc-tar,
  sources-tar,
  t-sparc-sunos,
}:
let
  sparc = import ./sparc.nix { inherit pkgs; };
  binutils-aout = import ./binutils-aout.nix { inherit pkgs; };

  t-sources = pkgs.runCommand "t-sources-3.1" { } ''
    mkdir -p $out/sources $out/tsystem
    gzip -dc ${sources-tar} | tar -xf - -C $out/sources
    chmod -R u+w $out
    # Strip precompiled objects shipped in the archive so everything builds from source.
    find $out/sources -type f ! -name '*.t' -delete
    patch -d $out/sources -p1 < ${./linux.patch}
  '';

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

      env = {
        T_IMAGE = image;
        SPARC_TAR = sparc-tar;
        # Nixpkgs's Clang wrapper passes -rtlib=compiler-rt even for -c compiles.
        NIX_CFLAGS_COMPILE = "-Wno-unused-command-line-argument";
      };

      installPhase = ''
        runHook preInstall
        install -Dm755 build/*.elf -t $out
        runHook postInstall
      '';
    };

  # Same derivation-builder interface as `t-sparc-sunos.run`, running a SPARC
  # Linux T binary directly under qemu-sparc.
  mkRunner =
    drv: exe:
    {
      name,
      inputs ? [ ],
      forms,
      heap ? 16000000,
      env ? { },
      install ? "",
    }:
    pkgs.runCommand name env ''
      ${pkgs.lib.concatMapStrings (dir: "cp -r --preserve=timestamps ${dir}/. .\n") inputs}
      chmod -R u+w .
      mkdir -p .t
      export TSYSTEM=''${TSYSTEM:-.t}
      # Run from a relative path: T records argv[0] in suspended images.
      cp ${drv}/${exe} .t/t
      : > build.log
      run_t() {
        echo "$1 (exit)" | ${pkgs.qemu-user}/bin/qemu-sparc .t/t -h ${toString heap} > .t/log 2>&1 || { cat .t/log; exit 1; }
        cat .t/log >> build.log
        if grep '^\*\* Error' .t/log; then exit 1; fi
      }
      ${pkgs.lib.concatMapStrings (f: "run_t ${pkgs.lib.escapeShellArg f}\n") forms}
      mkdir -p $out
      install -Dm644 build.log $out/build.log
      ${install}
    '';

  # Pass 1: using prebuilt SunOS T, compile the patched T and Orbit sources and
  # cold-link a base system image (new-aout.o) without the compiler.
  t-system = t-sparc-sunos.run {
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
      cp tsystem/new.o $out/tsystem/new-aout.o
    '';
  };

  # Pass 2: link new-aout.o with the Linux runtime, then run it under
  # qemu-sparc to load the compiled Orbit compiler and suspend the full image
  # (t-aout.o).
  t-new = (link-t "t-new" "${t-system}/tsystem/new-aout.o").overrideAttrs {
    disallowedRequisites = [
      sparc-tar
      t-sparc-sunos.st
      t-system
    ];
  };

  t-image = (mkRunner t-new "new.elf") {
    name = "t-image-3.1";
    inputs = [ t-system ];
    env = sparcbuild-env;
    heap = 24000000;
    forms = [
      "((*value t-implementation-env 'load-and-suspend-system) '(tsystem t) t)"
    ];
    install = ''
      install -Dm644 tsystem/t.o $out/t-aout.o
    '';
  };

  t-elf = (link-t "t-elf" "${t-image}/t-aout.o").overrideAttrs {
    disallowedRequisites = [
      sparc-tar
      t-sparc-sunos.st
      t-system
      t-new
    ];
  };

  t = pkgs.writeShellScriptBin "t" ''
    exec ${pkgs.qemu-user}/bin/qemu-sparc ${t-elf}/t.elf "$@"
  '';
in
{
  inherit
    t-system
    t-new
    t-image
    t-elf
    t
    ;
  run = mkRunner t-elf "t.elf";
}
