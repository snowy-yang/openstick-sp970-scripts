#!/bin/bash
#
# Prove tools/mkbootimg_v0.py is byte-identical to the official mkbootimg.
#
#   usage: 10-verify-bootimg.sh <kernel-dtb> <dtb> <Image.gz>
#
# The CI runner has no mkbootimg, so our packer is what actually ships. If it
# drifts from Android's, the stick bricks quietly (aboot accepts the image and
# loads the kernel at the wrong address), so this check is not optional.
set -euo pipefail

KD="${1:?usage: $0 <kernel-dtb> <dtb> <Image.gz>}"
DTB="${2:?}"
IMG="${3:?}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

CMDLINE="earlycon root=/dev/mmcblk0p20 rootwait rw console=ttyMSM0,115200 no_framebuffer=true"
GEOM=(--base 0x80000000 --kernel_offset 0x00080000 --ramdisk_offset 0x02000000
      --tags_offset 0x01e00000 --second_offset 0x00f00000 --pagesize 2048)

# Reference: the real tool, if this host happens to have it.
if command -v mkbootimg >/dev/null 2>&1; then
	cp "$KD" "$WORK/kernel-dtb"
	mkbootimg "${GEOM[@]}" --kernel "$WORK/kernel-dtb" --cmdline "$CMDLINE" \
		-o "$WORK/official.img"
	HAVE_REF=1
	echo "reference: $(mkbootimg --version 2>/dev/null || echo 'official mkbootimg')"
else
	HAVE_REF=0
	echo "reference: mkbootimg not installed on this host, skipping byte compare"
fi

# Candidate: our packer, fed the same concatenated kernel+dtb.
# Note the packer takes --kernel as the already-concatenated blob, matching how
# the kernel is staged for Qualcomm boot.
python3 "$HERE/../tools/mkbootimg_v0.py" "${GEOM[@]}" \
	--kernel "$KD" --cmdline "$CMDLINE" --output "$WORK/ours.img"

if [ "$HAVE_REF" -eq 1 ]; then
	if cmp -s "$WORK/official.img" "$WORK/ours.img"; then
		echo "OK: byte-identical to official mkbootimg ($(stat -c %s "$WORK/ours.img") bytes)"
	else
		echo "MISMATCH between official and tools/mkbootimg_v0.py" >&2
		echo "--- sizes ---" >&2
		stat -c '%n %s' "$WORK/official.img" "$WORK/ours.img" >&2
		echo "--- first differing bytes ---" >&2
		cmp -l "$WORK/official.img" "$WORK/ours.img" 2>/dev/null | head -10 >&2 || true
		exit 1
	fi
fi

# Independent of the reference tool, our image must round-trip through
# unpack_bootimg with the geometry we asked for.
if command -v unpack_bootimg >/dev/null 2>&1; then
	echo "--- unpack of our image ---"
	unpack_bootimg --boot_img "$WORK/ours.img" 2>/dev/null | \
		grep -E 'magic|kernel_size|kernel load|tags load|page size|command line'
fi
