# NetBSD/sparc in qemu-system-sparc, for running SunOS programs in a build
# through NetBSD's SunOS binary compatibility (COMPAT_SUNOS, in GENERIC).
# Statically linked SunOS programs need no Sun files; NetBSD is fetched from
# its CDN and boots with QEMU's own firmware. Its GENERIC kernel is as
# released, with one module of ours, netbsd/sunos_brk, that makes SunOS
# programs' break memory executable, as on SunOS. Only used to build: run's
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

  # The kernel headers, from NetBSD's source, for building sunos_brk: the
  # .h files in /usr/src/sys, for sparc only, with what bsd.kmodule.mk also
  # uses, as sys and common.
  syssrc = pkgs.fetchurl {
    urls = [
      "https://cdn.netbsd.org/pub/NetBSD/NetBSD-11.1/source/sets/syssrc.tgz"
      "https://ftp.netbsd.org/pub/NetBSD/NetBSD-11.1/source/sets/syssrc.tgz"
    ];
    sha256 = "6452a0681e127cc05718364bc28a341e7d50a5895d21e27c0db11efbe4e4053e";
  };
  headers = pkgs.runCommand "netbsd-11.1-sparc-headers" { } ''
    tar -xzf ${syssrc} --strip-components=2 --exclude='*/CVS' --exclude=usr/src/sys/external \
      --wildcards 'usr/src/sys/*' 'usr/src/common/include/*'
    find sys/arch -mindepth 1 -maxdepth 1 ! -name sparc -exec rm -r {} +
    find sys -type f ! -name '*.h' ! -path sys/conf/osrelease.sh -delete
    mkdir $out
    mv sys common $out
  '';

  # The disk is SCSI target 0 (sd0) and the transfer disk target 1 (sd1).
  qemu =
    "qemu-system-sparc -M SS-5 -m 256 -nographic"
    + " -drive file=vm/disk.qcow2,format=qcow2,if=scsi,bus=0,unit=0"
    + " -drive file=vm/xfer.img,format=raw,if=scsi,bus=0,unit=1";

  # The transfer disk: a tar file, with room for the output, which replaces
  # it. NetBSD sees no label, so /dev/rsd1c is the whole disk.
  xfer = tar: ''
    cp ${tar} vm/xfer.img
    truncate -s +512M vm/xfer.img
  '';

  # NetBSD installed on a disk, by netbsd/install.exp, which answers the
  # installer's questions and runs netbsd/install.sh.
  disk =
    pkgs.runCommand "netbsd-11.1-sparc-disk"
      {
        nativeBuildInputs = [
          pkgs.qemu
          pkgs.expect
        ];
      }
      ''
        mkdir vm in
        ln -s ${cd} vm/cd.iso
        qemu-img create -q -f qcow2 vm/disk.qcow2 1G
        cp ${../netbsd/install.sh} in/install.sh
        cp -r ${../netbsd/sunos_brk} in/sunos_brk
        cp -r ${headers}/* in
        (cd in && tar --format=ustar --owner=0 --group=0 --mode=u+w -cf ../in.tar *)
        ${xfer "in.tar"}
        expect -f ${../netbsd/install.exp}
        install -Dm644 vm/disk.qcow2 $out/disk.qcow2
      '';
in
{
  inherit disk;

  # The disk's rc.local runs the job at boot: it runs .run.sh from the
  # transfer disk, writes /t/out and .status, the exit status, back to it,
  # and powers off, which makes QEMU exit. The console is the build log.
  run =
    {
      name,
      inputs,
      script,
    }:
    pkgs.runCommand name { nativeBuildInputs = [ pkgs.qemu ]; } ''
      mkdir vm in
      qemu-img create -q -f qcow2 -b ${disk}/disk.qcow2 -F qcow2 vm/disk.qcow2

      ${pkgs.lib.concatMapStrings (dir: "cp -r ${dir}/. in\n") inputs}
      chmod -R u+w in
      cp ${pkgs.writeText "${name}.sh" ("out=/t/out\nexport out\nmkdir $out\n" + script)} in/.run.sh
      (cd in && tar --format=v7 -cf ../in.tar $(ls -A))
      ${xfer "in.tar"}

      timeout 6h ${qemu} < /dev/null

      mkdir $out
      tar -xf vm/xfer.img -C $out
      status=$(cat $out/.status)
      rm $out/.status
      if [ "$status" != 0 ]; then
        echo "${name}.sh failed with status $status"
        exit 1
      fi
    '';
}
