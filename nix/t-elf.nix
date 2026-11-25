# t.elf: the SPARC T executable (xt) linked with the runtime in runtime/.
# Built with the SPARC package set (nix/sparc.nix).
{
  lib,
  stdenv,
  python3,
  sparc-tar,
}:
stdenv.mkDerivation {
  pname = "t-elf";
  version = "3.1";

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [ ../Makefile ../runtime ../tools ];
  };

  nativeBuildInputs = [ python3 ];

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
}
