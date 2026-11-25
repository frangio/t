# T compiled from its sources by Yale's SPARC binary (st) on SunOS 4.1.4 in
# qemu-system-sparc: the compiled sources and new.o, the T system without
# its compiler as a T image. SunOS, its PROM and st are used only to build;
# nothing from them is in the output, which is what T's compiler and linker
# write.
{ pkgs, sparc-tar, sources-tar }:
let
  # Solaris 1.1.2 (SunOS 4.1.4) for SPARC, as archived by the Internet Archive.
  cd = pkgs.fetchurl {
    name = "solaris-1.1.2-sparc.iso";
    url = "https://archive.org/download/solaris112sparc/Solaris%201.1.2%20SPARC%20(704-4662-10)(Sun%20Microsystems%2C%20Inc.)(November%201994).iso";
    sha256 = "559c8455918029ffdaaf9890caf9f791c3a3604d2f2158793751b770593c0a3c";
  };

  # The SPARCstation 5 OpenBoot PROM, rev 2.15. QEMU's own firmware cannot
  # boot SunOS 4.
  prom = pkgs.fetchurl {
    name = "ss5.bin";
    urls = [
      "https://vtda.org/bits/ROMs/Sun/ss5.bin"
      "https://web.archive.org/web/20250928023641id_/http://vtda.org/bits/ROMs/Sun/ss5.bin"
    ];
    sha256 = "e7f40845504c65f4011278aa3e97a9810aa36775e6c199b715839fbc25eec45e";
  };

  vm =
    name: script:
    pkgs.runCommand name
      {
        nativeBuildInputs = [
          pkgs.qemu
          pkgs.tmux
          pkgs.python3
        ];
      }
      ''
        export TMUX_TMPDIR=$TMPDIR SHELL=${pkgs.runtimeShell} TERM=xterm
        mkdir vm
        ln -s ${cd} vm/cd.iso
        ln -s ${prom} vm/prom.bin
        ${script}
      '';

  # SunOS installed on a disk.
  disk = vm "sunos-4.1.4-disk" ''
    qemu-img create -q -f qcow2 vm/disk.qcow2 2G
    python3 -I ${../sunos/vm.py} install vm
    install -Dm644 vm/disk.qcow2 $out/disk.qcow2
  '';
in
vm "t-system-3.1" ''
  qemu-img create -q -f qcow2 -b ${disk}/disk.qcow2 -F qcow2 vm/disk.qcow2

  mkdir -p in/sources
  gzip -dc ${sources-tar} | tar -xf - -C in/sources
  chmod -R u+w in
  # Only the sources: the distribution also has them compiled.
  find in/sources -type f ! -name '*.t' -delete
  patch -d in/sources -p1 < ${../patches/sources.patch}
  mkdir in/tsystem
  gzip -dc ${sparc-tar} | tar -xOf - st > in/tsystem/xt
  chmod +x in/tsystem/xt
  cp ${../sunos/build.sh} in/build.sh
  tar --format=v7 -cf in.tar -C in sources tsystem build.sh
  python3 -I ${../sunos/xfer.py} write vm/xfer.img in.tar

  python3 -I ${../sunos/vm.py} run vm \
    'mkdir /t && cd /t && tar xf /dev/rsd1a' \
    'sh build.sh' \
    'tar cf /dev/rsd1a sources tsystem/new.o build.log'

  python3 -I ${../sunos/xfer.py} read vm/xfer.img out.tar
  mkdir $out
  tar -xf out.tar -C $out sources build.log
  tar -xf out.tar -C $out --strip-components=1 tsystem/new.o
''
