#!/bin/bash
#
# Produce the flashable SP970 boot image.
#
#   usage: 09-pack-images.sh [kernel-version]
#
# Inputs (from the kernel job): $OUT/Image.gz, $OUT/msm8916-sp970.dtb
# Output: $OUT/sp970-boot.img
#
# The root filesystem is packed separately (08-pack-rootfs.sh) so the two jobs
# can run in parallel.
#
# Boot geometry, per msm8916 convention — changing any of these yields a stick
# that either does not boot or boots the kernel at the wrong address:
#   base 0x80000000, kernel_offset 0x00080000  -> kernel at 0x80080000
#   tag_offset 0x01e00000                      -> tags (atags) at 0x81e00000
#   pagesize 2048
set -euo pipefail

KVER="${1:-6.18.67}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${OUT:-$HOME/sp970/out}"

log() { printf '\n=== %s ===\n' "$*"; }

[ -f "$OUT/Image.gz" ]          || { echo "missing $OUT/Image.gz" >&2; exit 1; }
[ -f "$OUT/msm8916-sp970.dtb" ] || { echo "missing $OUT/msm8916-sp970.dtb" >&2; exit 1; }

CMDLINE="earlycon root=/dev/mmcblk0p20 rootwait rw console=ttyMSM0,115200 no_framebuffer=true"
GEOM=(--base 0x80000000
      --kernel_offset 0x00080000
      --ramdisk_offset 0x02000000
      --tags_offset 0x01e00000
      --second_offset 0x00f00000
      --pagesize 2048)

log "concatenate kernel + dtb"
# Qualcomm boots a single blob: the dtb must follow the kernel image.
cat "$OUT/Image.gz" "$OUT/msm8916-sp970.dtb" > "$OUT/kernel-dtb"
echo "kernel-dtb: $(stat -c %s "$OUT/kernel-dtb") bytes"

log "build boot.img"
if command -v mkbootimg >/dev/null 2>&1; then
	echo "packer: official mkbootimg"
	mkbootimg "${GEOM[@]}" --kernel "$OUT/kernel-dtb" --cmdline "$CMDLINE" \
		-o "$OUT/sp970-boot.img"
else
	echo "packer: tools/mkbootimg_v0.py (byte-compatible, see 10-verify-bootimg.sh)"
	python3 "$HERE/../tools/mkbootimg_v0.py" "${GEOM[@]}" \
		--kernel "$OUT/kernel-dtb" --cmdline "$CMDLINE" \
		--output "$OUT/sp970-boot.img"
fi

ls -l "$OUT/sp970-boot.img"

log "header"
if command -v unpack_bootimg >/dev/null 2>&1; then
	unpack_bootimg --boot_img "$OUT/sp970-boot.img" 2>/dev/null | \
		grep -E 'magic|kernel_size|kernel load|tags load|page size|command line'
else
	python3 - "$OUT/sp970-boot.img" <<'PY'
import struct, sys
d = open(sys.argv[1], "rb").read()
magic = d[:8]
ksize, kaddr, rsize, raddr = struct.unpack_from("<IIII", d, 8)
ssize, saddr, taddr, page = struct.unpack_from("<IIII", d, 24)
print(f"magic: {magic}")
print(f"kernel_size: {ksize}")
print(f"kernel load address: 0x{kaddr:08x}")
print(f"ramdisk size: {rsize}")
print(f"second size: {ssize}")
print(f"kernel tags load address: 0x{taddr:08x}")
print(f"page size: {page}")
print(f"cmdline: {d[64:576].split(b'\x00')[0].decode(errors='replace')}")
assert magic == b"ANDROID!", "bad magic"
if magic != b"ANDROID!" or kaddr != 0x80080000 or taddr != 0x81e00000 or page != 2048:
    sys.exit("boot image geometry is wrong")
print("geometry OK")
PY
fi

log "checksums"
( cd "$OUT" && sha256sum sp970-boot.img > SHA256SUMS ) && cat "$OUT/SHA256SUMS"
