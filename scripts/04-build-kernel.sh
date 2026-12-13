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

log "generate + merge the board-only trim fragment"
# tools/trim-config.sh reads the platform and NIC-vendor symbol lists out of this
# tree and emits "disable everything that is not MSM8916". Merged *before*
# sp970.config so the board fragment has the last word on shared symbols.
TRIM="$OUT/trim-${KVER}.config"
bash "$HERE/../tools/trim-config.sh" "$TREE" "$TRIM"

log "merge config fragments"
"$HERE/merge-config.sh" "$TREE/.config" "$TRIM" "$HERE/../config/sp970.config"

log "resolve dependencies (olddefconfig)"
make -C "$TREE" olddefconfig
make -C "$TREE" -s savedefconfig
cmp -s "$TREE/defconfig" "$OUT/defconfig-sp970" 2>/dev/null || \
	install -m644 "$TREE/defconfig" "$OUT/defconfig-sp970"

# Report what the trimming actually achieved, so a regression is visible in the
# CI log instead of having to diff 300 KiB of .config by hand.
log "config size"
echo "  symbols =y : $(grep -c '=y$' "$TREE/.config")"
echo "  symbols =m : $(grep -c '=m$' "$TREE/.config")"
echo "  arm64 platforms enabled : $(grep -cE '^CONFIG_ARCH_[A-Z0-9_]+=y' "$TREE/.config")"
echo "  wired NIC vendors enabled: $(grep -cE '^CONFIG_NET_VENDOR[A-Z0-9_]*=y' "$TREE/.config")"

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

log "build Image.gz + dtb + modules (-j$JOBS)"
# Modules are built too: arm64 defconfig leaves ~1200 symbols as =m and the
# root filesystem ships none of its own, so this build is the only source of
# /lib/modules. Anything accidentally left =m would otherwise be missing at
# runtime, and this board has no initramfs to load a module from.
make -C "$TREE" -j"$JOBS" Image.gz dtbs modules

log "stage artifacts"
install -m644 "$TREE/arch/arm64/boot/Image.gz" "$OUT/Image.gz"
install -m644 "$TREE/arch/arm64/boot/dts/qcom/msm8916-sp970.dtb" "$OUT/msm8916-sp970.dtb"
install -m644 "$TREE/.config" "$OUT/config-${KVER}-sp970"

# Package the modules for the kernel's exact release so the rootfs job can
# unpack them into /lib/modules and nothing can drift out of sync.
#
# The tar is built from inside lib/modules and holds a bare "<release>/..."
# tree, NOT a leading "lib/" member. On Debian 13 /lib is a symlink to usr/lib,
# and a tar containing `lib/` would overwrite that symlink with a real
# directory during extraction, breaking /usr/bin/env and the whole userland.
REL="$(make -s -C "$TREE" kernelrelease)"
MODROOT="$OUT/modules-root"
rm -rf "$MODROOT"
make -C "$TREE" INSTALL_MOD_PATH="$MODROOT" modules_install
# build/ and source/ are symlinks into the build tree: useless on the device.
rm -rf "$MODROOT/lib/modules/$REL/build" "$MODROOT/lib/modules/$REL/source" 2>/dev/null || true
tar -C "$MODROOT/lib/modules" -cf "$OUT/modules-${KVER}.tar" "$REL"
rm -rf "$MODROOT"
echo "module tree: $(tar -tf "$OUT/modules-${KVER}.tar" | grep -c '\.ko') objects, top-level $(tar -tf "$OUT/modules-${KVER}.tar" | head -1)"

# lk2nd / Qualcomm aboot want the dtb appended to the kernel image.
cat "$OUT/Image.gz" "$OUT/msm8916-sp970.dtb" > "$OUT/sp970-kernel-dtb"

echo
ls -l "$OUT/Image.gz" "$OUT/msm8916-sp970.dtb" "$OUT/sp970-kernel-dtb" "$OUT/modules-${KVER}.tar"
echo "kernel release: $REL"
