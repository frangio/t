# objcopy from GNU binutils 2.30, the last release that reads SunOS a.out
# (bfd's sunos.c was removed in April 2018), for turning the T image, an
# a.out object, into an ELF one. Its maintainers recommend an old binutils
# for a.out. Only used to build: installed as aout-objcopy.
{ pkgs }:
pkgs.stdenv.mkDerivation {
  pname = "binutils-aout-objcopy";
  version = "2.30";

  src = pkgs.fetchurl {
    url = "mirror://gnu/binutils/binutils-2.30.tar.xz";
    hash = "sha256-bka4rq4vcno28L2VBeQFdopyIY8XlvDQl1fUUgmHGuY=";
  };

  # SPARC Linux ELF by default, with SunOS a.out (a.out-sunos-big) among its
  # other formats.
  configureFlags = [
    "--target=sparc-linux"
    "--disable-werror"
    "--disable-nls"
    "--disable-plugins"
  ];

  # C from 2018 for today's gcc.
  env.NIX_CFLAGS_COMPILE = "-fcommon -std=gnu11 -w";

  buildFlags = [ "all-binutils" ];
  makeFlags = [ "MAKEINFO=true" ];

  installPhase = ''
    runHook preInstall
    install -Dm755 binutils/objcopy $out/bin/aout-objcopy
    runHook postInstall
  '';
}
