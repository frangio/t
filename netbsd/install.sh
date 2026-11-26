# Install NetBSD/sparc on sd0 from the installer's shell, without sysinst:
# one partition, the base and etc sets from the CD (cd0), and the kernel
# from the tar file on sd1, which replaces the GENERIC one from kern-GENERIC.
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
for set in base etc kern-GENERIC; do
	tar xzpf /mnt2/sparc/binary/sets/$set.tgz
done
tar xf /dev/rsd1a netbsd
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

cd /
umount /mnt2
umount /mnt
