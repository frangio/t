# SunOS 4.1.4 in qemu-system-sparc, for running SunOS programs in a build.
# SunOS and its PROM are fetched from archives and only used to build: run's
# output is what the commands write, and has no reference to SunOS.
#
#   run { name; inputs; script; }
#
# is a derivation like runCommand's: it copies the directories in inputs
# into /t on SunOS and runs script (sh) there as root, with $out an empty
# directory, /t/out, whose contents become the output. It fails if script
# does.
{ pkgs }:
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
{
  inherit disk;

  run =
    {
      name,
      inputs,
      script,
    }:
    vm name ''
      qemu-img create -q -f qcow2 -b ${disk}/disk.qcow2 -F qcow2 vm/disk.qcow2

      mkdir in
      ${pkgs.lib.concatMapStrings (dir: "cp -r ${dir}/. in\n") inputs}
      chmod -R u+w in
      cp ${pkgs.writeText "${name}.sh" ("out=/t/out\nexport out\nmkdir $out\n" + script)} in/.run.sh
      (cd in && tar --format=v7 -cf ../in.tar $(ls -A))
      python3 -I ${../sunos/xfer.py} write vm/xfer.img in.tar

      python3 -I ${../sunos/vm.py} run vm \
        'mkdir /t && cd /t && tar xf /dev/rsd1a' \
        'sh .run.sh' \
        'cd /t/out && tar cf /dev/rsd1a .'

      python3 -I ${../sunos/xfer.py} read vm/xfer.img out.tar
      mkdir $out
      tar -xf out.tar -C $out
    '';
}
