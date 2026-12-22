# Cross-build for the iCam365 / EYEPLUS cameras.
#
# 🔴 TWO TOOLCHAINS. The platforms share an ABI and NOT a libc:
#     57.x Augentix -> uClibc-ng 1.0.38
#     47.x xmedia   -> musl   (ships /lib/ld-uClibc.so.0 as a SYMLINK to musl,
#                              so every static check agrees while the binary
#                              dies at relocation: __uClibc_main not found)
# Set TOOLCHAIN per target. Shared attributes:
#
#     ARMv7VE · EABI5 · VFPv4 · hard-float (VFP registers) · uClibc-ng 1.0.38
#     interpreter /lib/ld-uClibc.so.0
#
# ⚠️ A glibc toolchain (arm-linux-gnueabihf) produces binaries these cameras
# CANNOT load: wrong interpreter path and wrong libc. The failure is at exec
# time with a message that reads like a missing file, so it is easy to
# misdiagnose as a bad transfer. Use the uClibc toolchain or nothing.
#
# Toolchain: Bootlin armv7-eabihf--uclibc--stable, gcc 14.3.0
#   https://toolchains.bootlin.com/downloads/releases/toolchains/armv7-eabihf/

TOOLCHAIN ?= $(HOME)/toolchains/armv7-eabihf--uclibc--stable-2025.08-1
CC        := $(TOOLCHAIN)/bin/arm-linux-gcc
STRIP     := $(TOOLCHAIN)/bin/arm-linux-strip

# -no-pie: the vendor binaries are not PIE, and matching them removes a variable
#          from any "why won't it run" investigation.
# -static is deliberately NOT the default — uClibc static binaries are large and
#          /tmp is a ~29 MB tmpfs. Use `make static` if you need to run on a unit
#          whose libc you have not verified.
CFLAGS    := -O2 -march=armv7-a -mfpu=vfpv4 -mfloat-abi=hard -no-pie -Wall -Wextra
LDFLAGS   :=

SRC  := $(wildcard src/*.c)
BINS := $(patsubst src/%.c,build/%,$(SRC))

.PHONY: all clean static check card

all: $(BINS)

build/%: src/%.c | build
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)
	@$(MAKE) --no-print-directory check BIN=$@

build:
	@mkdir -p build

static: CFLAGS += -static
static: clean all

# 🔴 VERIFY THE ABI, EVERY BUILD. A binary that compiles is not a binary that
# runs: the camera rejects a wrong interpreter or float ABI at exec time, and
# the error looks like a missing file. Cheaper to assert here than to debug on
# a device with no strace and no od.
check:
	@echo "  ABI check: $(BIN)"
	@if file $(BIN) | grep -q 'statically linked'; then \
	  echo "    ✅ static — no interpreter needed (libc-agnostic, runs on BOTH platforms)"; \
	elif file $(BIN) | grep -q 'interpreter /lib/ld-uClibc.so.0'; then \
	  echo "    ✅ interpreter /lib/ld-uClibc.so.0"; \
	  echo "    ⚠️  path matches on BOTH platforms but 47.x is musl — this proves nothing"; \
	else \
	  echo "    🔴 WRONG INTERPRETER — will not run on the camera"; exit 1; \
	fi
	@readelf -A $(BIN) | grep -q 'Tag_CPU_arch: v7' \
	  && echo "    ✅ ARMv7" || { echo "    🔴 wrong CPU arch"; exit 1; }
	@readelf -A $(BIN) | grep -q 'Tag_ABI_VFP_args: VFP registers' \
	  && echo "    ✅ hard-float (VFP registers)" \
	  || { echo "    🔴 soft-float ABI — will fault or silently corrupt args"; exit 1; }

# Stage builds onto the fleet SD card.
# ⚠️ The card is VFAT, which carries NO EXECUTE BIT. A binary run straight from
# /mnt fails with "Permission denied", which reads as a broken build. It must be
# copied to /tmp (or /home) and chmod +x there — see dev/README.md.
# 🔴 VERIFY A DEVICE, NOT A PATH. A mountpoint directory outlives the device
# that was mounted on it, so `test -d` passes after the card is pulled and the
# copy lands silently in an ordinary directory. That happened: builds were
# "staged" to a card that was physically in a camera at the time, and the
# camera went on running the previous binary. Same shape as trusting an ELF
# interpreter path or an ONVIF unique_id — a name standing in for an identity.
card:
	@test -n "$(CARD)" || { echo "  set CARD=/media/jp/ICAMDBG"; exit 22; }
	@findmnt -rn -o SOURCE "$(CARD)" >/dev/null 2>&1 \
	  || { echo "  🔴 $(CARD) is not a MOUNTED filesystem — is the card in?"; exit 22; }
	@test -n "$(wildcard build/*)" || { echo "  🔴 nothing built — run make first"; exit 22; }
	@mkdir -p "$(CARD)/bin"
	@cp -v build/* "$(CARD)/bin/"
	@sync
	@echo "  --- verifying bytes actually landed (cp reporting success is not proof):"
	@for f in build/*; do \
	  b=$$(basename $$f); \
	  if cmp -s "$$f" "$(CARD)/bin/$$b"; then echo "    ✅ $$b identical on card"; \
	  else echo "    🔴 $$b DIFFERS or missing on card"; exit 1; fi; \
	done
	@echo "  staged. On the camera: cp /mnt/bin/<x> /tmp/ && chmod +x /tmp/<x> && /tmp/<x>"

clean:
	@rm -rf build
