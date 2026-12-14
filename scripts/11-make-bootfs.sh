#!/bin/bash
#
# Build the lk2nd boot partition: a small ext2-compatible filesystem holding
# only extlinux.conf, the kernel and the DTB.
#
#   usage: 11-make-bootfs.sh <kernel-out-dir> <output-img> [size-MiB]
#
# WHY a separate boot partition instead of putting the kernel in rootfs:
#
# lk2nd's filesystem driver (lib/fs/ext2) is an ancient ext2 implementation:
#   * ext2_mount() rejects any ro_compat feature beyond
#     SPARSE_SUPER | LARGE_FILE                    (ext2.c: err = -3)
#   * file data is addressed ONLY through the legacy i_block[] direct/indirect
#     block pointers (io.c: file_block_to_fs_block). There is no extent-tree
#     code at all.
#
# So a normal Debian rootfs (mkfs.ext4 defaults: extent, 64bit, metadata_csum)
# either fails to mount or yields garbage when the kernel file is read.
# Rather than crippling the real rootfs to a 1993-era format, this puts the
# three files lk2nd actually needs on their own tiny ext2 filesystem in the
# `boot` partition, and leaves rootfs as a modern ext4.
#
# lk2nd scans every leaf block device of at least LK2ND_BOOT_MIN_SIZE (16 MiB),
# mounting each and looking for /extlinux/extlinux.conf, so a 64 MiB boot
# partition is found. Its GPT label starting with "boot" also exempts it from
# the size test.
set -euo pipefail

KOUT="${1:?usage: $0 <kernel-out-dir> <output-img> [size-MiB]}"
OUT="${2:?usage: $0 <kernel-out-dir> <output-img> [size-MiB]}"
SIZE_MB="${3:-60}"

if [ "$(id -u)" -eq 0 ]; then SUDO=""; else SUDO="sudo"; fi
log() { printf '\n=== %s ===\n' "$*"; }

[ -f "$KOUT/Image.gz" ]          || { echo "missing $KOUT/Image.gz" >&2; exit 1; }
[ -f "$KOUT/msm8916-sp970.dtb" ] || { echo "missing $KOUT/msm8916-sp970.dtb" >&2; exit 1; }

# Kernel command line.
#
# root= must be resolvable by the kernel WITHOUT an initramfs. early-lookup.c
# accepts exactly three forms: PARTUUID=, PARTLABEL=, and /dev/<name>.
# Filesystem LABEL=/UUID= are NOT among them - those are parsed by blkid in an
# initramfs, which this board does not use. (An earlier revision of this
# project used root=LABEL=..., which could only ever have failed.)
#
# The rootfs GPT partition is created by Qualcomm's stock GPT and is referred to
# as "rootfs" by lk2nd's fastboot. PARTLABEL= is used rather than a hardcoded
# mmcblk0pNN because the partition NUMBER is not documented anywhere reliable,
# while the label is what lk2nd itself prints.
ROOT_SPEC="${ROOT_SPEC:-PARTLABEL=rootfs}"

CMDLINE="earlycon root=${ROOT_SPEC} rootwait rw console=ttyMSM0,115200 no_framebuffer=true"

log "make ext2-compatible boot filesystem (${SIZE_MB} MiB)"
rm -f "$OUT"
truncate -s "${SIZE_MB}M" "$OUT"
# Feature set must satisfy BOTH:
#   lk2nd ext2_mount():  ro_compat subset of {sparse_super, large_file}
#   no extents:          so the kernel file uses i_block[] addressing
mkfs.ext4 -q -F -L sp970-boot \
	-O ^has_journal,^extent,^64bit,^metadata_csum,^flex_bg,^dir_index,^resize_inode,^huge_file,^extra_isize,^dir_nlink \
	-I 128 \
	"$OUT"

MNT="$(mktemp -d)"
cleanup() { $SUDO umount -lf "$MNT" 2>/dev/null || true; rmdir "$MNT" 2>/dev/null || true; }
trap cleanup EXIT

$SUDO mount -o loop "$OUT" "$MNT"

log "install kernel, dtb and extlinux.conf"
$SUDO mkdir -p "$MNT/extlinux"
$SUDO cp -f "$KOUT/Image.gz"          "$MNT/Image.gz"
$SUDO cp -f "$KOUT/msm8916-sp970.dtb" "$MNT/msm8916-sp970.dtb"

# lk2nd decompresses a gzip kernel itself (extlinux.c: is_gzip_package() ->
# decompress()), so Image.gz is used directly: 10 MiB instead of 28 MiB.
$SUDO tee "$MNT/extlinux/extlinux.conf" >/dev/null <<EOF
DEFAULT sp970
PROMPT 0
TIMEOUT 5

# Booted by lk2nd: it reads this file from the boot partition, patches the DTB
# (fills /memory from SMEM), then jumps into the kernel.
LABEL sp970
    LINUX /Image.gz
    DEVICETREE /msm8916-sp970.dtb
    APPEND ${CMDLINE}
EOF

# Ubuntu/Debian tooling (boot-deploy, flash-kernel) looks for this name too.
$SUDO ln -sf /extlinux/extlinux.conf "$MNT/extlinux.conf" 2>/dev/null || true

$SUDO umount "$MNT"
rmdir "$MNT" 2>/dev/null || true
trap - EXIT

log "verify"
e2fsck -f -y "$OUT" >/dev/null 2>&1 || true
dumpe2fs -h "$OUT" 2>/dev/null | grep -E 'Filesystem features|Block count|Block size|Inode size'

$SUDO mkdir -p "$MNT"
$SUDO mount -o loop,ro "$OUT" "$MNT"
echo "--- extlinux.conf ---"
$SUDO sed 's/^/  /' "$MNT/extlinux/extlinux.conf"
echo "--- files ---"
$SUDO ls -l "$MNT" "$MNT/extlinux"
$SUDO umount "$MNT"
rmdir "$MNT" 2>/dev/null || true

log "kernel inode must use legacy block mapping (no EXTENTS flag)"
$SUDO debugfs -R 'stat /Image.gz' "$OUT" 2>/dev/null | grep -E 'Flags|BLOCKS' | head -3

ls -l "$OUT"
echo
echo "root= used: $ROOT_SPEC"
echo "cmdline   : $CMDLINE"
