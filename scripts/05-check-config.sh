#!/bin/bash
#
# Validate a *.config fragment against the symbols a kernel tree actually defines.
#
#   usage: 05-check-config.sh /path/to/linux-6.18.67 [fragment.config]
#
# Why: `make olddefconfig` silently discards symbols that do not exist, so a
# typo (CONFIG_LEDS_TRIGGER_PHY0TX) or a wrong driver name (CONFIG_ATH10K for a
# WCN36xx radio) yields a config that builds fine and then fails on the board.
# This catches that before a 20-minute build.
#
# Set-based diff via `grep -vxF -f` deliberately, not `comm`: comm needs both
# inputs in an identical strict collation and fails noisily otherwise.
set -uo pipefail

TREE="${1:?usage: $0 <kernel-tree> [fragment]}"
FRAG="${2:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../config/sp970.config}"

[ -d "$TREE" ] || { echo "no such tree: $TREE" >&2; exit 1; }
[ -f "$FRAG" ] || { echo "no such fragment: $FRAG" >&2; exit 1; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# 1. every symbol declared by any Kconfig in the tree, as a BARE name
#    (Kconfig declares "config ARCH_QCOM", not "config CONFIG_ARCH_QCOM")
find "$TREE" -name 'Kconfig*' -not -path '*/.git/*' -print0 2>/dev/null \
	| xargs -0 awk '/^[[:space:]]*(menu)?config[[:space:]]+[A-Za-z0-9_]+$/ { print $NF }' \
	| tr -d '\r' | LC_ALL=C sort -u > "$WORK/known"

# 2. symbols the fragment wants to set, stripped to the same bare form
grep -E '^CONFIG_[A-Z0-9_]+=' "$FRAG" | sed 's/^CONFIG_//;s/=.*$//' | tr -d '\r' \
	| LC_ALL=C sort -u > "$WORK/wanted"

echo "fragment : $FRAG"
echo "tree     : $TREE"
echo "declared : $(wc -l < "$WORK/known") config symbols in this tree"
echo "wanted   : $(wc -l < "$WORK/wanted") symbols in fragment"
echo

# 3. wanted-but-not-declared
grep -vxF -f "$WORK/known" "$WORK/wanted" > "$WORK/unknown" || true

if [ -s "$WORK/unknown" ]; then
	echo "UNKNOWN SYMBOLS (silently dropped by olddefconfig):"
	sed 's/^/  /' "$WORK/unknown"
	echo
	echo "FAIL: $(wc -l < "$WORK/unknown") unknown symbol(s)"
	exit 1
fi

echo "OK: every symbol in the fragment exists in this tree"

# ---------------------------------------------------------------------------
# Boot-critical guard.
#
# Existence is necessary but not sufficient: a fragment can disable a *parent*
# switch and silently remove the drivers it gates. That happened for real with
# CONFIG_COMMON_CLK_QCOM, whose =n removed QCOM_CLK_SMD_RPM/QCOM_CLK_RPM and
# left a kernel that could not clock eMMC or CPUFreq — every symbol involved
# was individually "valid", so only a targeted check catches it.
#
# This list is the minimum for the board to reach userspace with Wi-Fi and the
# USB gadget. It is intentionally explicit rather than derived.
REQUIRED=(
	CONFIG_ARCH_QCOM
	CONFIG_COMMON_CLK_QCOM
	CONFIG_QCOM_CLK_SMD_RPM
	CONFIG_QCOM_CLK_RPM
	CONFIG_QCOM_RPMPD
	CONFIG_QCOM_CPR
	CONFIG_QCOM_TSENS
	CONFIG_QCOM_SMEM
	CONFIG_QCOM_SMD_RPM
	CONFIG_QCOM_SMP2P
	CONFIG_QCOM_SMSM
	CONFIG_QCOM_WCNSS_PIL
	CONFIG_QCOM_WCNSS_CTRL
	CONFIG_WCN36XX
	CONFIG_MAC80211_LEDS
	CONFIG_RPMSG_QCOM_SMD
	CONFIG_REGULATOR_QCOM_SPMI
	CONFIG_REGULATOR_QCOM_SMD_RPM
	CONFIG_MFD_SPMI_PMIC
	CONFIG_PINCTRL_MSM8916
	CONFIG_PINCTRL_QCOM_SPMI_PMIC
	CONFIG_MMC_SDHCI_MSM
	CONFIG_SERIAL_MSM_CONSOLE
	CONFIG_USB_GADGET
	CONFIG_USB_CONFIGFS
	CONFIG_USB_CONFIGFS_NCM
	CONFIG_LEDS_GPIO
	CONFIG_KEYBOARD_GPIO
	CONFIG_NF_TABLES
	CONFIG_NFT_NAT
	CONFIG_NFT_MASQ
	CONFIG_EXT4_FS
	CONFIG_DMADEVICES
	CONFIG_QCOM_BAM_DMA
)

CONF="${CONF:-}"
if [ -n "$CONF" ] && [ -f "$CONF" ]; then
	echo
	echo "boot-critical check against $CONF"
	bad=0
	for opt in "${REQUIRED[@]}"; do
		if grep -qxF "${opt}=y" "$CONF"; then
			printf '  ok      %s\n' "$opt"
		else
			printf '  MISSING %s\n' "$opt"
			bad=$((bad + 1))
		fi
	done
	if [ "$bad" -ne 0 ]; then
		echo "FAIL: $bad boot-critical option(s) would be absent from the kernel"
		exit 1
	fi
	echo "OK: all boot-critical options are enabled"
fi
