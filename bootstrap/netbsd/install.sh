# Install NetBSD/sparc on sd0 from the installer's shell, without sysinst:
# one partition, the base, etc, comp and kern-GENERIC sets from the CD
# (cd0), the sunos_brk module, built from the tar file on sd1, and an
# rc.local that runs a job from sd1 at boot.
set -e

# The geometry QEMU gives a 1 GB disk.
cat > /tmp/proto <<EOF
type: SCSI
disk: qemu
label: netbsd
bytes/sector: 512
sectors/track: 63
tracks/cylinder: 16
sectors/cylinder: 1008
cylinders: 2080
total sectors: 2097152
8 partitions:
 a: 2096640 0 4.2BSD 0 0 0
 c: 2096640 0 unused 0 0
EOF
disklabel -R -r sd0 /tmp/proto
newfs /dev/rsd0a > /dev/null
mount /dev/sd0a /mnt
mount_cd9660 /dev/cd0a /mnt2

cd /mnt
for set in base etc comp kern-GENERIC; do
	tar xzpf /mnt2/sparc/binary/sets/$set.tgz
done
cp usr/mdec/boot boot
/usr/sbin/installboot /dev/rsd0c usr/mdec/bootxx /boot

echo '/dev/sd0a / ffs rw 1 1' > etc/fstab
# Only what running commands needs.
cat >> etc/rc.conf <<EOF
rc_configured=YES
hostname=netbsd
no_swap=YES
savecore=NO
postfix=NO
cron=NO
inetd=NO
virecover=NO
EOF
(cd dev && sh MAKEDEV all)

# The sunos_brk module, which makes SunOS programs' break memory executable,
# as on SunOS, loaded at boot. It is built with the new system's compiler,
# from the source and the kernel headers in the tar file on sd1, which has
# sunos_brk, sys and common: a subset of /usr/src.
(cd tmp && tar xf /dev/rsd1c sunos_brk sys common)
chroot /mnt sh -ec '
	cd /tmp/sunos_brk
	make S=/tmp/sys
	modules=/stand/sparc/$(uname -r)/modules
	mkdir -p $modules/sunos_brk
	cp sunos_brk.kmod $modules/sunos_brk
'
rm -rf tmp/sunos_brk tmp/sys tmp/common
echo sunos_brk > etc/modules.conf
echo modules=YES >> etc/rc.conf

# sd1 has no label, so its raw partition, c, is the whole disk: a tar file
# with the job's inputs and its script, .run.sh, which writes its output to
# /t/out. Replace it with a tar file of the output and the script's exit
# status, .status, and power off; halt syncs the disks first.
cat > etc/rc.local <<'EOF'
HOME=/root
export HOME
mkdir /t
cd /t
tar xf /dev/rsd1c
sh .run.sh
status=$?
mkdir -p out
echo $status > out/.status
(cd out && tar cf /dev/rsd1c .)
halt -p
EOF

cd /
umount /mnt2
umount /mnt
