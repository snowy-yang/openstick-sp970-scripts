#!/bin/bash
#
# Apply the SP970 board support to a pristine 6.18.y mainline tree.
#
#   usage: 02-prepare-tree.sh /path/to/linux-6.18.67
#
# Idempotent: it overwrites the board DTS and re-applies a single Makefile
# line, so re-running it after editing the DTS in the workspace is safe.
set -euo pipefail

KVER="${KVER:-6.18.67}"
TREE="${1:-$HOME/sp970/src/linux-${KVER}}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DTS_SRC="${DTS_SRC:-$HERE/../dts/msm8916-sp970.dts}"

[ -d "$TREE/arch/arm64/boot/dts/qcom" ] || { echo "not a kernel tree: $TREE" >&2; exit 1; }
[ -f "$DTS_SRC" ] || { echo "missing board dts: $DTS_SRC" >&2; exit 1; }

echo "tree   : $TREE"
echo "kernel : $(make -s -C "$TREE" kernelversion 2>/dev/null || grep -m1 SUBLEVEL "$TREE/Makefile")"

install -m644 "$DTS_SRC" "$TREE/arch/arm64/boot/dts/qcom/msm8916-sp970.dts"
echo "installed: arch/arm64/boot/dts/qcom/msm8916-sp970.dts"

MK="$TREE/arch/arm64/boot/dts/qcom/Makefile"
LINE='dtb-$(CONFIG_ARCH_QCOM)	+= msm8916-sp970.dtb'

if grep -qxF "$LINE" "$MK"; then
	echo "Makefile: already lists msm8916-sp970.dtb"
else
	# Keep the board alphabetically next to the other msm8916 sticks.
	# The msm8916-* block ends right before the first msm8939-* entry.
	if grep -qE '^dtb-\$\(CONFIG_ARCH_QCOM\).*=.*msm8939' "$MK"; then
		awk -v line="$LINE" '
			!done && /^dtb-\$\(CONFIG_ARCH_QCOM\).*=.*msm8939/ {
				print line; done=1
			}
			{ print }
		' "$MK" > "$MK.new"
		mv "$MK.new" "$MK"
	else
		printf '%s\n' "$LINE" >> "$MK"
	fi
	echo "Makefile: added msm8916-sp970.dtb"
fi

echo "--- board dtb lines ---"
grep -nE 'msm8916-(sp970|thwc|yiming)' "$MK"
