# t.elf: the SPARC T executable (xt) linked with the runtime in runtime/.
# Built with the SPARC package set (nix/sparc.nix).
{
  lib,
  stdenv,
  xt,
}:
stdenv.mkDerivation {
  pname = "t-elf";
  version = "3.1";

  src = lib.fileset.toSource {
    root = ../runtime;
    fileset = lib.fileset.difference ../runtime (lib.fileset.maybeMissing ../runtime/build);
  };

  env = {
    XT = xt;
    # The clang wrapper adds -rtlib=compiler-rt to compile-only commands too.
    NIX_CFLAGS_COMPILE = "-Wno-unused-command-line-argument";
  };

  installPhase = ''
    runHook preInstall
    install -Dm755 build/t.elf -t $out
    runHook postInstall
  '';
}
