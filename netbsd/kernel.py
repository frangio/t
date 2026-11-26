"""Make NetBSD/sparc's GENERIC kernel give brk memory execute permission.

  kernel.py IN OUT

T allocates its heaps with sbrk and runs code in them: compiled files that
it loads, and code it writes as it links. SunOS's break is executable;
NetBSD's sys_obreak maps it read-write only, so the first jump into loaded
code faults and T reports "reference to non-existent memory". This changes
the protection that sys_obreak passes to uvm_map from UVM_PROT_RW to
UVM_PROT_RWX.

The flags are UVM_MAPFLAG(UVM_PROT_RW, UVM_PROT_ALL, UVM_INH_COPY,
UVM_ADV_NORMAL, UVM_FLAG_AMAPPAD|UVM_FLAG_FIXED|UVM_FLAG_OVERLAY|
UVM_FLAG_COPYONW) = 0x1b0713, built by `sethi %hi(0x1b0400), %g1;
or %g1, 0x313, %g1`; the protection is the low three bits of the or's
immediate.
"""
import sys

OLD = bytes.fromhex('030006c1' '82106313')  # sethi; or %g1, 0x313, %g1
NEW = bytes.fromhex('030006c1' '82106317')  # or %g1, 0x317, %g1

kernel = open(sys.argv[1], 'rb').read()
if kernel.count(OLD) != 1:
    sys.exit(f'{sys.argv[1]}: expected sys_obreak\'s map flags once, found {kernel.count(OLD)}')
with open(sys.argv[2], 'wb') as f:
    f.write(kernel.replace(OLD, NEW))
