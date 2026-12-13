#!/bin/bash
#
# One-shot first-boot fixups for the SP970 Debian image.
#
# The image ships a rootfs sized for the flash tool; the eMMC partition on a
# real board is the full 4 GiB, so grow the filesystem once. Safe to run again:
# resize2fs is a no-op when the fs already fills the device.
set -euo pipefail

MARK=/var/lib/sp970-firstboot.done
[ -e "$MARK" ] && exit 0

# Root device as the kernel sees it (PARTUUID is used on the cmdline instead of
# a fixed /dev/mmcblk0pN so this keeps working across repartitions).
ROOTDEV="$(findmnt -no SOURCE / || true)"

if [ -n "$ROOTDEV" ]; then
	echo "sp970-firstboot: root is $ROOTDEV"
	# Grow the partition table entry, then the filesystem.
	DISK="/dev/$(lsblk -no PKNAME "$ROOTDEV" 2>/dev/null | head -1)"
	PARTNUM="$(cat "/sys/class/block/$(basename "$ROOTDEV")/partition" 2>/dev/null || true)"
	if [ -n "$DISK" ] && [ -n "$PARTNUM" ] && [ -b "$DISK" ]; then
		echo "sp970-firstboot: growing ${DISK} partition ${PARTNUM}"
		growpart "$DISK" "$PARTNUM" 2>/dev/null || true
		resize2fs "$ROOTDEV" 2>/dev/null || true
	fi
fi

# Host key regeneration is handled by ssh's own first-start logic.
systemctl enable --now ssh.service 2>/dev/null || true

date -u > "$MARK"
echo "sp970-firstboot: done"
