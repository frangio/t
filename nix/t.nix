# Builds T 3.1 and its Orbit compiler from the February 1993 distribution into
# t.elf, a standalone 32-bit SPARCv8 Linux executable.
{ pkgs, netbsd }:
let
  sparc = import ./sparc.nix { inherit pkgs; };
  binutils-aout = import ./binutils-aout.nix { inherit pkgs; };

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

  # Prebuilt SunOS/SPARC T executable from the distribution, used to bootstrap.
  st = pkgs.runCommand "st-3.1" { } ''
    gzip -dc ${sparc-tar} | tar -xOf - st > $out
  '';
  t-sunos = import ./t-sunos.nix {
    inherit pkgs netbsd;
    t = st;
  };

  t-sources = pkgs.runCommand "t-sources-3.1" { } ''
    mkdir -p $out/sources $out/tsystem
    gzip -dc ${sources-tar} | tar -xf - -C $out/sources
    chmod -R u+w $out
    # Strip precompiled objects shipped in the archive so everything builds from source.
    find $out/sources -type f ! -name '*.t' -delete
    patch -d $out/sources -p1 < ${../patches/sources.patch}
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

  # Bootstrap stage 1: using the original SunOS binary under NetBSD, compile
  # the patched T and Orbit sources and link a base system image (new-aout.o)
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
      cp tsystem/new.o $out/tsystem/new-aout.o
    '';
  };

  # Links a SunOS a.out T heap image with the SPARC Linux runtime into an ELF binary.
  link-t =
    pname: image:
    sparc.stdenv.mkDerivation {
      inherit pname;
      version = "3.1";

      src = pkgs.lib.fileset.toSource {
        root = ../.;
        fileset = pkgs.lib.fileset.unions [ ../Makefile ../runtime ];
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
        install -Dm755 build/*.elf -t $out
        runHook postInstall
      '';
    };

  # Bootstrap stage 2: because the compiled system targets Linux rather than
  # SunOS, link new-aout.o with the Linux runtime first, then run it under
  # qemu-sparc to load the compiled Orbit compiler and suspend the full image
  # (t-aout.o).
  t-new = link-t "t-new" "${t-system}/tsystem/new-aout.o";
  t-image = pkgs.runCommand "t-image-3.1" sparcbuild-env ''
    cp -r --preserve=timestamps ${t-system}/sources sources
    chmod -R u+w sources
    mkdir tsystem
    # Run from a relative path: T records argv[0] in the suspended image.
    cp ${t-new}/new.elf new
    echo "((*value t-implementation-env 'load-and-suspend-system) '(tsystem t) t) (exit)" |
      ${pkgs.qemu-user}/bin/qemu-sparc new -h 24000000 > build.log 2>&1 ||
      { cat build.log; exit 1; }
    if grep '^\*\* Error' build.log; then exit 1; fi
    install -Dm644 tsystem/t.o $out/t-aout.o
    install -Dm644 build.log -t $out
  '';

  t-elf = (link-t "t-elf" "${t-image}/t-aout.o").overrideAttrs (old: {
    disallowedRequisites = old.disallowedRequisites ++ [ t-new ];
  });
in
{
  inherit
    t-sunos
    t-system
    t-new
    t-image
    t-elf
    ;
}
