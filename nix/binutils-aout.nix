# GNU binutils 2.30 was the last release supporting SunOS a.out
# (a.out-sunos-big); its objcopy converts T's a.out heap images to ELF.
{ pkgs }:
pkgs.stdenv.mkDerivation {
  pname = "binutils-aout-objcopy";
  version = "2.30";

  src = pkgs.fetchurl {
    url = "mirror://gnu/binutils/binutils-2.30.tar.xz";
    hash = "sha256-bka4rq4vcno28L2VBeQFdopyIY8XlvDQl1fUUgmHGuY=";
  };

  configureFlags = [
    # Registers both elf32-sparc and a.out-sunos-big in BFD.
    "--target=sparc-linux"
    "--disable-werror"
    "--disable-nls"
    "--disable-plugins"
  ];

  env.NIX_CFLAGS_COMPILE = "-fcommon -std=gnu11 -w";

  buildFlags = [ "all-binutils" ];
  makeFlags = [ "MAKEINFO=true" ];

  installPhase = ''
    runHook preInstall
    install -Dm755 binutils/objcopy $out/bin/aout-objcopy
    runHook postInstall
  '';
}
