#!/bin/bash
#
# Configure + build the SP970 arm64 kernel (6.18.y mainline).
#
#   usage: 04-build-kernel.sh [kernel-version] [jobs]
#
# Produces, in $OUT:
#   Image.gz                  the kernel image
#   msm8916-sp970.dtb         the SP970 device tree
#   sp970-kernel-dtb          Image.gz + dtb concatenated, ready for lk2nd/aboot
#   config-<ver>-sp970        the resolved .config, for the record
#   linux-image-*.deb         optional Debian package (booted system install)
set -euo pipefail

KVER="${1:-6.18.67}"
JOBS="${2:-$(nproc)}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${SRC:-$HOME/sp970/src}"
OUT="${OUT:-$HOME/sp970/out}"
TREE="$SRC/linux-${KVER}"

export ARCH=arm64
export CROSS_COMPILE=aarch64-linux-gnu-
# Never let a config prompt hang the build (an unset symbol would block on stdin)
export KCONFIG_NOSILENTUPDATE=0

log() { printf '\n=== %s ===\n' "$*"; }

[ -d "$TREE" ] || { echo "missing kernel tree: $TREE" >&2; exit 1; }
mkdir -p "$OUT"

log "kernel $KVER  jobs $JOBS"
echo "cross : $(command -v ${CROSS_COMPILE}gcc)"
${CROSS_COMPILE}gcc --version | head -1

log "base config: defconfig"
make -C "$TREE" defconfig

log "merge SP970 fragment"
"$HERE/merge-config.sh" "$TREE/.config" "$HERE/../config/sp970.config"

log "resolve dependencies (olddefconfig)"
make -C "$TREE" olddefconfig
make -C "$TREE" -s savedefconfig
cmp -s "$TREE/defconfig" "$OUT/defconfig-sp970" 2>/dev/null || \
	install -m644 "$TREE/defconfig" "$OUT/defconfig-sp970"

# Fail fast if a fragment symbol silently failed to apply.
log "verify critical options survived"
missing=0
for opt in \
	CONFIG_ARCH_QCOM=y \
	CONFIG_QCOM_WCNSS_PIL=y \
	CONFIG_QCOM_WCNSS_CTRL=y \
	CONFIG_WCN36XX=y \
	CONFIG_USB_CONFIGFS=y \
	CONFIG_USB_CONFIGFS_NCM=y \
	CONFIG_MMC_SDHCI_MSM=y \
	CONFIG_SERIAL_MSM_CONSOLE=y \
	CONFIG_PINCTRL_MSM8916=y ; do
	if grep -qxF "$opt" "$TREE/.config"; then
		echo "  ok      $opt"
	else
		echo "  MISSING $opt"
		missing=$((missing + 1))
	fi
done
if grep -qxF 'CONFIG_QCOM_BAM_DMUX=y' "$TREE/.config"; then
	echo "  WARN    CONFIG_QCOM_BAM_DMUX is y (modem path should stay off)"
fi
[ "$missing" -eq 0 ] || { echo "refusing to build: $missing critical option(s) missing" >&2; exit 1; }

log "build Image.gz + dtb (-j$JOBS)"
make -C "$TREE" -j"$JOBS" Image.gz dtbs

log "stage artifacts"
install -m644 "$TREE/arch/arm64/boot/Image.gz" "$OUT/Image.gz"
install -m644 "$TREE/arch/arm64/boot/dts/qcom/msm8916-sp970.dtb" "$OUT/msm8916-sp970.dtb"
install -m644 "$TREE/.config" "$OUT/config-${KVER}-sp970"

# lk2nd / Qualcomm aboot want the dtb appended to the kernel image.
cat "$OUT/Image.gz" "$OUT/msm8916-sp970.dtb" > "$OUT/sp970-kernel-dtb"

echo
ls -l "$OUT/Image.gz" "$OUT/msm8916-sp970.dtb" "$OUT/sp970-kernel-dtb"
echo "kernel release: $(make -s -C "$TREE" kernelrelease)"
