#!/bin/bash
#
# One-shot first-boot fixups for the SP970.
#
# IMPORTANT, verified on real hardware: this board does NOT grow its root
# filesystem by itself. The partition table is fixed before the kernel boots,
# so the image has to fit the root partition it is flashed into. Growing is
# therefore best-effort only — it matters if the image was flashed into a
# larger partition than the stock ~3.3 GiB one, and is a no-op otherwise.
set -euo pipefail

MARK=/var/lib/sp970-firstboot.done
[ -e "$MARK" ] && exit 0

say() { printf 'sp970-firstboot: %s\n' "$*"; }

ROOTDEV="$(findmnt -no SOURCE / 2>/dev/null || true)"

if [ -n "$ROOTDEV" ]; then
	say "root is $ROOTDEV"
	DISK="/dev/$(lsblk -no PKNAME "$ROOTDEV" 2>/dev/null | head -1)"
	PARTNUM="$(cat "/sys/class/block/$(basename "$ROOTDEV")/partition" 2>/dev/null || true)"

	FS_SIZE="$(dumpe2fs -h "$ROOTDEV" 2>/dev/null | awk -F': *' '/Block count/{b=$2} /Block size/{s=$2} END{if (s) printf "%d", b*s}')"
	DEV_SIZE="$(blockdev --getsize64 "$ROOTDEV" 2>/dev/null || echo 0)"

	if [ -n "$FS_SIZE" ] && [ "${DEV_SIZE:-0}" -gt 0 ] && [ "$FS_SIZE" -ge "$DEV_SIZE" ]; then
		say "filesystem already fills the partition, nothing to grow"
	else
		say "growing ${DISK:-?} partition ${PARTNUM:-?} (best effort)"
		if [ -n "$DISK" ] && [ -n "$PARTNUM" ] && [ -b "$DISK" ]; then
			growpart "$DISK" "$PARTNUM" 2>/dev/null || say "growpart failed (expected if the partition already spans the disk)"
			resize2fs "$ROOTDEV" 2>/dev/null || say "resize2fs failed"
		else
			say "cannot identify disk/partition, skipping"
		fi
	fi
fi

# sshd regenerates its host keys on first start; just make sure it is enabled.
systemctl enable --now ssh.service 2>/dev/null || true

date -u > "$MARK"
say "done"
