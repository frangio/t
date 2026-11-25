"""A raw disk for moving a tar file in and out of SunOS.

  xfer.py write IMG TAR   make IMG: a Sun disk label, and TAR in partition a
  xfer.py read IMG TAR    copy partition a of IMG, a tar file, to TAR

SunOS sees the disk as sd1 (SCSI target 1), and tar reads and writes
partition a directly as /dev/rsd1a. The geometry is 16 heads of 64 sectors,
so a cylinder is 1024 blocks; partition a starts at cylinder 1, after the
label, and c covers the disk.
"""
import struct
import sys

NHEAD, NSECT, NCYL = 16, 64, 256  # 128 MB
CYL = NHEAD * NSECT * 512


def label():
    """Return a SunOS struct dk_label for the disk."""
    b = bytearray(512)
    text = b'xfer cyl 256 alt 0 hd 16 sec 64'
    b[:len(text)] = text
    # rpm, pcyl, apc, gap1, gap2, intrlv, ncyl, acyl, nhead, nsect, bhead, ppart
    struct.pack_into('>12H', b, 420, 3600, NCYL, 0, 0, 0, 1, NCYL, 0, NHEAD, NSECT, 0, 0)
    # The partition map: starting cylinder and size in blocks.
    parts = [(1, (NCYL - 1) * NHEAD * NSECT), (0, 0), (0, NCYL * NHEAD * NSECT)] + [(0, 0)] * 5
    for i, (cyl, blocks) in enumerate(parts):
        struct.pack_into('>II', b, 444 + 8 * i, cyl, blocks)
    struct.pack_into('>H', b, 508, 0xDABE)
    # The checksum makes the XOR of all 256 halfwords zero.
    x = 0
    for (w,) in struct.iter_unpack('>H', bytes(b[:510])):
        x ^= w
    struct.pack_into('>H', b, 510, x)
    return bytes(b)


def main(op, img, tar):
    if op == 'write':
        with open(tar, 'rb') as f:
            data = f.read()
        if len(data) > (NCYL - 1) * CYL:
            sys.exit(f'{tar} does not fit in {img}')
        with open(img, 'wb') as f:
            f.write(label())
            f.seek(CYL)
            f.write(data)
            f.truncate(NCYL * CYL)
    elif op == 'read':
        with open(img, 'rb') as f:
            f.seek(CYL)
            data = f.read()
        with open(tar, 'wb') as f:
            f.write(data)
    else:
        sys.exit(__doc__)


if __name__ == '__main__':
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
