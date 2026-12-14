#!/bin/bash
#
# Produce the flashable SP970 boot partition image.
#
#   usage: 09-pack-images.sh [kernel-version]
#
# Inputs (from the kernel job): $OUT/Image.gz, $OUT/msm8916-sp970.dtb
# Output: $OUT/sp970-boot.img
#
# IMPORTANT: despite the .img name this is NOT an Android boot image. It is a
# small ext2-compatible filesystem holding extlinux.conf + kernel + DTB.
#
# Why: lk2nd does not read Android boot images from the boot partition. Its
# lk2nd_scan_devices() (lk2nd/boot/boot.c) mounts each leaf partition and looks
# for /extlinux/extlinux.conf. The Android-boot fallback in that function only
# runs after every filesystem scan has failed, and it expects the *stock*
# vendor image, not ours.
#
# And lk2nd's ext2 driver cannot read a modern ext4 filesystem at all:
#   * ext2_mount() rejects ro_compat beyond SPARSE_SUPER|LARGE_FILE (err -3)
#   * file blocks are addressed only via legacy i_block[] pointers; there is no
#     extent support, so an extent-mapped file reads back as garbage.
#
# Hence this two-partition scheme:
#   boot  (this file)  ext2-compatible fs, kernel + dtb + extlinux.conf
#   rootfs             normal modern ext4, untouched
# which keeps the real root filesystem modern and confines the legacy format to
# the three files lk2nd needs.
set -euo pipefail

KVER="${1:-6.18.67}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${OUT:-$HOME/sp970/out}"

log() { printf '\n=== %s ===\n' "$*"; }

[ -f "$OUT/Image.gz" ]          || { echo "missing $OUT/Image.gz" >&2; exit 1; }
[ -f "$OUT/msm8916-sp970.dtb" ] || { echo "missing $OUT/msm8916-sp970.dtb" >&2; exit 1; }

log "build ext2-compatible boot filesystem"
# 60 MiB is comfortably over lk2nd's LK2ND_BOOT_MIN_SIZE (16 MiB) and under the
# 64 MiB boot partition.
BOOTFS_MB="${BOOTFS_MB:-60}"
bash "$HERE/11-make-bootfs.sh" "$OUT" "$OUT/sp970-boot.img" "$BOOTFS_MB"

log "does it fit the boot partition?"
# Stock GPT gives boot 64 MiB (0x4000000).
SIZE=$(stat -c %s "$OUT/sp970-boot.img")
PART=67108864
echo "  image     : $SIZE bytes"
echo "  partition : $PART bytes (64 MiB)"
if [ "$SIZE" -gt "$PART" ]; then
	echo "FAIL: boot filesystem does not fit the boot partition" >&2
	exit 1
fi
echo "  fits: yes"

log "checksums"
( cd "$OUT" && sha256sum sp970-boot.img > SHA256SUMS ) && cat "$OUT/SHA256SUMS"
