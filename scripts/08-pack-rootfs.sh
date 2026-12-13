#!/bin/bash
#
# Pack a directory into an ext4 image the SP970 can boot from.
#
#   usage: 08-pack-rootfs.sh [size-MiB]
#
# The stock partition table gives the root filesystem about 3.3 GiB, and the
# board does NOT resize it on boot (verified on real hardware: "设备端不会自动
# 扩容"). So the image must already fit the partition it is flashed into —
# default 3000 MiB leaves headroom, and `fastboot flash rootfs` writes exactly
# this image. Growing into a bigger partition later is possible but is not
# assumed anywhere.
#
# Environment: ROOT (source directory), OUT (destination directory)
set -euo pipefail

SIZE_MB="${1:-3000}"
ROOT="${ROOT:?ROOT must be set to the populated rootfs}"
OUT="${OUT:?OUT must be set to the artifact directory}"
NAME="${ROOTFS_NAME:-sp970-rootfs.img}"

if [ "$(id -u)" -eq 0 ]; then SUDO=""; else SUDO="sudo"; fi
log() { printf '\n=== %s ===\n' "$*"; }

[ -d "$ROOT" ] || { echo "no rootfs at $ROOT" >&2; exit 1; }
mkdir -p "$OUT"
IMG="$OUT/$NAME"

log "create ext4 image (${SIZE_MB} MiB)"
rm -f "$IMG"
truncate -s "${SIZE_MB}M" "$IMG"
mkfs.ext4 -q -F -L sp970-root -E root_owner=0:0 "$IMG"

MNT="$(mktemp -d)"
cleanup() { $SUDO umount -lf "$MNT" 2>/dev/null || true; rmdir "$MNT" 2>/dev/null || true; }
trap cleanup EXIT

$SUDO mount -o loop "$IMG" "$MNT"

log "copy rootfs"
# -a keeps permissions/symlinks; -HAX preserves hardlinks, ACLs, xattrs, which
# systemd needs (it sets capabilities via xattrs on several binaries).
if ! $SUDO rsync -aHAX --numeric-ids "$ROOT"/ "$MNT"/ 2>/dev/null; then
	echo "rsync failed, falling back to cp -a"
	$SUDO cp -a "$ROOT"/. "$MNT"/
fi

log "runtime directories"
for d in dev proc sys run tmp; do $SUDO mkdir -p "$MNT/$d"; done
$SUDO chmod 1777 "$MNT/tmp"
$SUDO chmod 755 "$MNT/run" "$MNT/dev" "$MNT/proc" "$MNT/sys"
# /dev must start empty: the kernel mounts devtmpfs over it, but a stale node
# copied from the build host (e.g. a loop device) confuses early udev.
$SUDO rm -rf "$MNT/dev"/*
$SUDO rm -f "$MNT/etc/machine-id"

# Do not ship the build host's ssh host keys; ssh regenerates them on first boot.
$SUDO rm -f "$MNT"/etc/ssh/ssh_host_*

$SUDO umount "$MNT"
rmdir "$MNT"

log "fsck + shrink to minimal size"
e2fsck -f -y "$IMG" >/dev/null 2>&1 || true
# Shrinking keeps the artifact small; first boot grows it back to fill eMMC.
MIN_MB="$(dumpe2fs -h "$IMG" 2>/dev/null | awk -F': *' '/Block count/{b=$2} /Block size/{s=$2} END{printf "%d", (b*s)/1048576 + 32}')"
if [ -n "$MIN_MB" ] && [ "$MIN_MB" -gt 0 ] 2>/dev/null; then
	resize2fs "$IMG" "${MIN_MB}M" >/dev/null 2>&1 || true
	truncate -s "${MIN_MB}M" "$IMG"
fi

log "result"
ls -l "$IMG"
echo "--- ext4 ---"
dumpe2fs -h "$IMG" 2>/dev/null | grep -E 'Filesystem volume name|Block count|Block size|Free blocks'
echo "--- mountable? ---"
T="$(mktemp -d)"
if $SUDO mount -o loop,ro "$IMG" "$T" 2>/dev/null; then
	echo "mount OK; top level:"
	ls "$T" | tr '\n' ' '; echo
	echo "kernel prompt: $(cat "$T/etc/debian_version" 2>/dev/null || echo '?')"
	$SUDO umount "$T"
else
	echo "MOUNT FAILED" >&2
	rmdir "$T"
	exit 1
fi
rmdir "$T" 2>/dev/null || true

( cd "$OUT" && sha256sum "$NAME" > SHA256SUMS-rootfs && cat SHA256SUMS-rootfs )
