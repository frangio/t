# newlib for 32-bit SPARC, built with sparc-elf-cc.
#
# Installed as $out/include and $out/lib/{libc,libm}.a. System calls are not
# included (--disable-newlib-supplied-syscalls): the runtime provides read,
# write, sbrk and the rest on top of Linux.
{
  stdenv,
  fetchurl,
  sparc-toolchain,
}:
stdenv.mkDerivation (finalAttrs: {
  pname = "newlib-sparc";
  version = "4.5.0.20241231";

  src = fetchurl {
    url = "https://sourceware.org/pub/newlib/newlib-${finalAttrs.version}.tar.gz";
    sha256 = "33f12605e0054965996c25c1382b3e463b0af91799001f5bb8c0630f2ec8c852";
  };

  nativeBuildInputs = [ sparc-toolchain ];

  # newlib's top-level configure expects a separate build directory.
  preConfigure = ''
    mkdir build
    cd build
  '';
  configureScript = "../configure";
  configurePlatforms = [ ];
  dontDisableStatic = true;
  configureFlags = [
    "--target=sparc-elf"
    "--disable-multilib"
    "--disable-newlib-supplied-syscalls"
    "--disable-newlib-multithread"
    "--enable-newlib-io-long-long"
    "CC_FOR_TARGET=sparc-elf-cc"
  ];
  env.CFLAGS_FOR_TARGET = toString [
    "-O2"
    "-ffunction-sections"
    "-fdata-sections"
    # Old-style C in newlib that clang rejects by default.
    "-Wno-error=implicit-function-declaration"
    "-Wno-error=int-conversion"
  ];

  enableParallelBuilding = true;
  buildFlags = [ "all-target-newlib" ];
  installTargets = [ "install-target-newlib" ];

  postInstall = ''
    mv $out/sparc-elf/include $out/sparc-elf/lib $out/
    rmdir $out/sparc-elf
    rm $out/lib/libg.a # a copy of libc.a
  '';

  # Target libraries: nothing for the host fixup steps to do.
  dontFixup = true;
})
