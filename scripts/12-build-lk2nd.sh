#!/bin/bash
#
# Build lk1st/lk2nd for msm8916 from upstream source.
#
#   usage: 12-build-lk2nd.sh [target] [--with-lk2nd-boot]
#
#   target            lk1st-msm8916 (default) or lk2nd-msm8916
#   --with-lk2nd-boot add -DWITH_LK2ND_BOOT=1
#
# WHY this may be necessary, verified against the device:
#
# lk2nd's fastboot refuses to write a non-Android-boot image to a partition
# whose name starts with "boot" (or is "recovery"), unless it was built with
# WITH_LK2ND_BOOT:
#
#   app/aboot/aboot.c:3949
#     if (!IS_ENABLED(WITH_LK2ND_BOOT) &&
#         ((sz < BOOT_MAGIC_SIZE) || memcmp(data, BOOT_MAGIC, BOOT_MAGIC_SIZE)))
#             fastboot_fail("image is not a boot image");
#
# Because this project puts an *ext2 filesystem* in the boot partition (see
# scripts/11-make-bootfs.sh for why), a stock lk2nd rejects it with exactly that
# error. Rebuilding with the macro removes the restriction:
#
#   before: strings lk | grep "not a boot image"  -> "image is not a boot image"
#   after : (no such string; the branch is compiled out)
#
# This is the ONLY source change this project makes to lk2nd, and it is a
# compile-time flag appended to the project makefile, not a code edit.
#
# Toolchain: arm-none-eabi-*. On Fedora:
#   sudo dnf install arm-none-eabi-gcc-cs arm-none-eabi-binutils-cs \
#                    arm-none-eabi-newlib
set -euo pipefail

TARGET="${1:-lk1st-msm8916}"
WITH_BOOT=0
for a in "$@"; do
	[ "$a" = "--with-lk2nd-boot" ] && WITH_BOOT=1
done

SRC="${LK2ND_SRC:-$HOME/lk2nd}"
OUT="${LK2ND_OUT:-$HOME/sp970/out}"
JOBS="${JOBS:-$(nproc)}"

log() { printf '\n=== %s ===\n' "$*"; }

command -v arm-none-eabi-gcc >/dev/null 2>&1 || {
	echo "arm-none-eabi-gcc not found. Install the bare-metal ARM toolchain:" >&2
	echo "  Fedora: sudo dnf install arm-none-eabi-gcc-cs arm-none-eabi-binutils-cs arm-none-eabi-newlib" >&2
	exit 1
}

if [ ! -d "$SRC" ]; then
	log "clone lk2nd"
	git clone --depth=1 https://github.com/msm8916-mainline/lk2nd.git "$SRC"
fi

log "source"
git -C "$SRC" log --oneline -1
echo "toolchain: $(arm-none-eabi-gcc --version | head -1)"

if [ "$WITH_BOOT" -eq 1 ]; then
	log "enable WITH_LK2ND_BOOT"
	# Appended to the project makefile rather than passed as DEFINES+= on the
	# command line: a command-line assignment *replaces* the makefile's own
	# DEFINES accumulator and drops CACHE_LINE and friends, which fails to
	# compile.
	if ! grep -q 'WITH_LK2ND_BOOT=1' "$SRC/lk2nd/project/base.mk"; then
		cat >> "$SRC/lk2nd/project/base.mk" <<'EOF'

# Allow flashing a non-Android-boot image into the boot partition.
# See scripts/12-build-lk2nd.sh for the full explanation.
DEFINES += WITH_LK2ND_BOOT=1
EOF
	fi
	tail -5 "$SRC/lk2nd/project/base.mk"
fi

log "build $TARGET"
make -C "$SRC" clean >/dev/null 2>&1 || true
make -C "$SRC" "$TARGET" -j"$JOBS" TOOLCHAIN_PREFIX=arm-none-eabi-

BIN="$SRC/build-$TARGET"
[ -f "$BIN/emmc_appsboot.mbn" ] || { echo "build produced no emmc_appsboot.mbn" >&2; exit 1; }

log "result"
ls -l "$BIN/emmc_appsboot.mbn"
file "$BIN/emmc_appsboot.mbn"

mkdir -p "$OUT"
install -m644 "$BIN/emmc_appsboot.mbn" "$OUT/$TARGET.mbn"

log "verify the boot-image restriction is gone"
if strings "$BIN/lk" | grep -q 'image is not a boot image'; then
	echo "  WARNING: the 'not a boot image' check is still present"
	echo "           (WITH_LK2ND_BOOT did not take effect)"
else
	echo "  OK: boot partition accepts any image"
fi

echo
echo "flashed artifact: $OUT/$TARGET.mbn"
echo "flash with       : fastboot flash aboot $OUT/$TARGET.mbn"
echo
echo "NOTE: aboot is the bootloader. A bad write there is the one operation that"
echo "      can make the device unrecoverable without EDL. Verify the image boots"
echo "      before relying on it, and keep a known-good copy if you have one."
