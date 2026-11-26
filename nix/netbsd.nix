# NetBSD/sparc in qemu-system-sparc, for running SunOS programs in a build
# through NetBSD's SunOS binary compatibility (COMPAT_SUNOS, in GENERIC).
# Statically linked SunOS programs need no Sun files; NetBSD is fetched from
# its CDN and boots with QEMU's own firmware. Only used to build: run's
# output is what the commands write, and has no reference to NetBSD.
#
#   run { name; inputs; script; }
#
# is a derivation like runCommand's, and like sunos.nix's run: it copies the
# directories in inputs into /t on NetBSD and runs script (sh) there as
# root, with $out an empty directory, /t/out, whose contents become the
# output. It fails if script does.
{ pkgs }:
let
  cd = pkgs.fetchurl {
    urls = [
      "https://cdn.netbsd.org/pub/NetBSD/images/11.1/NetBSD-11.1-sparc.iso"
      "https://ftp.netbsd.org/pub/NetBSD/images/11.1/NetBSD-11.1-sparc.iso"
    ];
    sha256 = "4a8985ecf7d21dad66c34c184d1535a9f901ee4ccc4d962c37558545b63b4636";
  };

  # The GENERIC kernel from the CD, with executable brk memory, as on SunOS
  # (see netbsd/kernel.py).
  kernel =
    pkgs.runCommand "netbsd-11.1-sparc-kernel"
      {
        nativeBuildInputs = [
          pkgs.xorriso
          pkgs.python3
        ];
      }
      ''
        xorriso -osirrox on -indev ${cd} -extract /sparc/binary/kernel/netbsd-GENERIC.gz netbsd.gz 2>/dev/null
        gzip -dc netbsd.gz > netbsd
        python3 -I ${../netbsd/kernel.py} netbsd $out
      '';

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
        ${script}
      '';

  # NetBSD installed on a disk.
  disk = vm "netbsd-11.1-sparc-disk" ''
    ln -s ${cd} vm/cd.iso
    qemu-img create -q -f qcow2 vm/disk.qcow2 1G
    mkdir in
    cp ${../netbsd/install.sh} in/install.sh
    cp ${kernel} in/netbsd
    (cd in && tar --format=v7 -cf ../in.tar install.sh netbsd)
    python3 -I ${../sunos/xfer.py} write vm/xfer.img in.tar
    python3 -I ${../netbsd/vm.py} install vm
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

      python3 -I ${../netbsd/vm.py} run vm \
        'mkdir /t && cd /t && tar xf /dev/rsd1a' \
        'sh .run.sh' \
        'cd /t/out && tar cf /dev/rsd1a .'

      python3 -I ${../sunos/xfer.py} read vm/xfer.img out.tar
      mkdir $out
      tar -xf out.tar -C $out
    '';
}
