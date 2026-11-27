# Build build/t.elf, T linked with the runtime, and test it with
# `make check`.
#
# Run inside the SPARC build environment (bootstrap/default.nix, or `nix develop`),
# which sets CC, LD and OBJCOPY to SPARC tools that find newlib and
# compiler-rt. T_IMAGE is a T image, such as t-aout.o from `nix build .#t-image`,
# and SPARC_TAR is sparc.tar.Z from the T 3.1 distribution, for the C and
# assembly files the distribution links T with.

CFLAGS  = -std=gnu11 -O2 -Wall -Wextra -Werror -ffunction-sections -fdata-sections
# Yale's C, as it is; <nlist.h> and <pwd.h> are SunOS's, sparcassist.c
# declares errno itself, which newlib's <errno.h> defines as a macro, and
# double.h says how T aligns doubles.
YALE_CFLAGS = -std=gnu89 -O2 -w -Iruntime/include -include errno.h -include double.h
# The stack stays executable, as it was on SunOS.
LDFLAGS = -T runtime/t.ld -z max-page-size=0x1000 -z execstack \
          --gc-sections --no-warn-rwx-segments
# newlib's libm and libc, and compiler-rt's builtins, which it also installs
# as libgcc.a.
LIBS    = -lm -lc -lgcc

STEM = $(if $(T_IMAGE),$(patsubst %-aout,%,$(basename $(notdir $(T_IMAGE)))),t)
SRCS = crt0.S start.c \
       errlist.c signal.c sigtramp.S syscalls.c unsupported.c users.c linux.S
YALE = sparc_start_t sparcassist expand float
OBJS = $(addprefix build/,$(addsuffix .o,$(basename $(SRCS)) $(YALE) $(STEM)-elf))

build/$(STEM).elf: $(OBJS) runtime/t.ld
	$(LD) $(LDFLAGS) -o $@ $(OBJS) $(LIBS)

# The T image, a SunOS a.out object (OMAGIC) as T's linker and suspender
# write it, as an ELF object, by binutils 2.30's objcopy (bootstrap/binutils-aout.nix):
# C names without SunOS's leading _; of the image's own symbols, only the two
# that sparc_start_t.s jumps to stay global (T's linker also exports its
# procedures, such as nlistone, which the runtime defines too); and text and
# data renamed so that t.ld keeps them together at 0x2000.
build/$(STEM)-elf.o: $(T_IMAGE) | build
	aout-objcopy -I a.out-sunos-big -O elf32-sparc --remove-leading-char \
	  -G big_bang -G interrupt_dispatcher \
	  --rename-section .text=.xt.text --rename-section .data=.xt.data $< $@

build/%.c: $(SPARC_TAR) | build
	gzip -dc $< | tar -xOf - $*.c > $@

# For ELF: no leading _ on C names, and .text for SunOS's .seg "text".
build/sparc_start_t.s: $(SPARC_TAR) | build
	gzip -dc $< | tar -xOf - sparc_start_t.s | \
	  sed 's/\.seg "text"/.text/; s/_start_t/start_t/' > $@

build/sparcassist.o build/expand.o build/float.o: build/%.o: build/%.c runtime/include/*.h
	$(CC) $(YALE_CFLAGS) -c -o $@ $<

build/sparc_start_t.o: build/sparc_start_t.s
	$(CC) -c -o $@ $<

build/%.o: runtime/%.c runtime/linux.h runtime/include/*.h | build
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
