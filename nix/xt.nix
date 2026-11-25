# The SPARC T executable from the distribution, taken apart for linking:
#
#   $out/xt        the original SunOS a.out file, unchanged
#   $out/xt.info   its layout, imports and relocations (tools/aout.py info)
#   $out/xt.bin    the bytes SunOS loaded into memory (text and data), with
#                  the FSR encodings QEMU rejects fixed (tools/aout.py)
#   $out/xt.ld     linker script symbols: load address, size, entry points
{
  runCommand,
  python3,
  t3-1-files,
}:
runCommand "t3.1-sparc-xt"
  {
    nativeBuildInputs = [ python3 ];
  }
  ''
    mkdir $out
    gzip -dc ${t3-1-files."sparc.tar.Z"} | tar -xOf - sparc/xt > $out/xt
    python3 -I ${../tools/aout.py} info $out/xt > $out/xt.info
    python3 -I ${../tools/aout.py} image $out/xt $out/xt.bin $out/xt.ld
  ''
