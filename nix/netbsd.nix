# Runs build scripts inside a NetBSD/sparc QEMU guest, used to execute
# SunOS/SPARC binaries via NetBSD's COMPAT_SUNOS emulation.
{ pkgs }:
let
  cd = pkgs.fetchurl {
    urls = [
      "https://cdn.netbsd.org/pub/NetBSD/images/11.1/NetBSD-11.1-sparc.iso"
      "https://ftp.netbsd.org/pub/NetBSD/images/11.1/NetBSD-11.1-sparc.iso"
    ];
    sha256 = "4a8985ecf7d21dad66c34c184d1535a9f901ee4ccc4d962c37558545b63b4636";
  };

  # SPARC kernel headers needed to build the sunos_brk module during install.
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

  qemu =
    "qemu-system-sparc -M SS-5 -m 256 -nographic"
    + " -drive file=vm/disk.qcow2,format=qcow2,if=scsi,bus=0,unit=0"
    + " -drive file=vm/xfer.img,format=raw,if=scsi,bus=0,unit=1";

  # Host-guest I/O uses a raw, unlabeled second SCSI drive (sd1 / /dev/rsd1c)
  # holding a tar archive, padded so the guest can write its output tar back.
  xfer = tar: ''
    cp ${tar} vm/xfer.img
    truncate -s +512M vm/xfer.img
  '';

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
        (cd in && tar --format=ustar --owner=0 --group=0 --mode=u+w --mtime=@$SOURCE_DATE_EPOCH -cf ../in.tar *)
        ${xfer "in.tar"}
        expect -f ${../netbsd/install.exp}
        install -Dm644 vm/disk.qcow2 $out/disk.qcow2
      '';
in
{
  inherit disk;

  # Unpacks `inputs` into /t in an ephemeral VM, runs `script` with $out=/t/out,
  # and copies $out into the Nix store. The base image's /etc/rc.local (see
  # netbsd/install.sh) runs /t/.run.sh at boot, tars /t/out and .status back to
  # sd1, and halts.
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
      (cd in && tar --format=v7 --mtime=@$SOURCE_DATE_EPOCH -cf ../in.tar $(ls -A))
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
