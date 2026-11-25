# Build build/t.elf: the T executable (xt) linked with this runtime.
#
# Run inside the SPARC build environment (nix/t-elf.nix, or `nix develop`),
# which sets CC, LD and OBJCOPY to SPARC tools that find newlib and
# compiler-rt. XT is the directory with xt.bin and xt.ld (nix/xt.nix).

CFLAGS  = -std=gnu11 -O2 -Wall -Wextra -Werror -ffunction-sections -fdata-sections
# The stack stays executable, as it was on SunOS.
LDFLAGS = -L $(XT) -T t.ld -z max-page-size=0x1000 -z execstack \
          --gc-sections --no-warn-rwx-segments
# newlib, and compiler-rt's builtins, which it also installs as libgcc.a.
LIBS    = -lc -lgcc

SRCS = crt0.S start.c link.c \
       arith.S ctype.c errlist.c libm.c signal.c stdio.c syscalls.c \
       unsupported.c users.c linux.c
OBJS = $(addprefix build/,$(addsuffix .o,$(basename $(SRCS))))

build/t.elf: $(OBJS) build/xt.o t.ld $(XT)/xt.ld
	$(LD) $(LDFLAGS) -o $@ $(OBJS) build/xt.o $(LIBS)

# xt's memory image as an object file with one section, .xt.
build/xt.o: $(XT)/xt.bin | build
	$(OBJCOPY) -I binary -O elf32-sparc -B sparc \
	  --rename-section .data=.xt,alloc,load,contents,data $< $@

build/%.o: %.c sunos.h linux.h xt.h | build
	$(CC) $(CFLAGS) -c -o $@ $<

build/%.o: %.S | build
	$(CC) -c -o $@ $<

build:
	mkdir -p $@

clean:
	rm -rf build

.PHONY: clean
