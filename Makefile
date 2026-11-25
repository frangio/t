# Build build/t.elf, the T executable (xt) linked with the runtime, and
# test it with `make check`.
#
# Run inside the SPARC build environment (nix/t-elf.nix, or `nix develop`),
# which sets CC, LD and OBJCOPY to SPARC tools that find newlib and
# compiler-rt. SPARC_TAR is sparc.tar.Z from the T 3.1 distribution.

CFLAGS  = -std=gnu11 -O2 -Wall -Wextra -Werror -ffunction-sections -fdata-sections
# The stack stays executable, as it was on SunOS.
LDFLAGS = -T runtime/t.ld -z max-page-size=0x1000 -z execstack \
          --gc-sections --no-warn-rwx-segments
# newlib's libm and libc, and compiler-rt's builtins, which it also installs
# as libgcc.a.
LIBS    = -lm -lc -lgcc

SRCS = crt0.S start.c link.c \
       arith.S ctype.c errlist.c signal.c sigtramp.S stdio.c syscalls.c \
       unsupported.c users.c linux.S
OBJS = $(addprefix build/,$(addsuffix .o,$(basename $(SRCS)))) build/xt.o

# Fail unless t.elf is free of the Sun code that aout.py removes from xt.
build/t.elf: $(OBJS) runtime/t.ld build/xt tools/no-sun.py
	$(LD) $(LDFLAGS) -o $@ $(OBJS) $(LIBS)
	python3 -B tools/no-sun.py build/xt $@ $$($(CC) -print-file-name=libm.a)

build/xt: $(SPARC_TAR) | build
	gzip -dc $< | tar -xOf - sparc/xt > $@

build/xt.bin build/xt.S &: build/xt tools/aout.py
	python3 -I tools/aout.py $< build/xt.bin build/xt.S

build/xt.o: build/xt.S build/xt.bin
	$(CC) -c -o $@ $<

build/%.o: runtime/%.c runtime/sunos.h runtime/linux.h runtime/xt.h | build
	$(CC) $(CFLAGS) -c -o $@ $<

build/%.o: runtime/%.S | build
	$(CC) -c -o $@ $<

build:
	mkdir -p $@

check: build/t.elf
	TSYSTEM=$(abspath tsystem) sh tools/test-repl.sh qemu-sparc $(abspath build/t.elf)

# The same test with our emulator in place of qemu-sparc.
check-emulator: build/t.elf
	cargo build --release --manifest-path emulator/Cargo.toml
	TSYSTEM=$(abspath tsystem) sh tools/test-repl.sh $(abspath emulator/target/release/emulator) $(abspath build/t.elf)

clean:
	rm -rf build

.PHONY: check check-emulator clean
.DELETE_ON_ERROR:
