#!/bin/bash
#
# Wi-Fi helpers for the SP970.
#
# Two jobs, both learned from real hardware experience with this board:
#
#  1. Make the radio usable at all. mainline's msm8916 remoteproc loads
#     "wcnss.mdt" from /lib/firmware; Debian does not ship it. Report that
#     clearly instead of failing silently with no wlan0.
#
#  2. Give the board a stable Wi-Fi identity. The stock image is known to hit
#     `ASSOC-REJECT status_code=31` after a reflash, because the MAC changed and
#     a router with MAC binding rejects it. `cloned-mac-address stable` pins a
#     MAC per connection name so a reflash does not lose network access.
#
# Wi-Fi is also the *only* escape hatch when the USB gadget is torn down, so
# getting it right matters for the network-sharing feature itself: the gadget is
# the thing being shared, and the uplink is Wi-Fi.
set -euo pipefail

FW_DIR="${FW_DIR:-/lib/firmware}"
RADIO="${SP970_WIFI_IFACE:-wlan0}"

say() { printf 'sp970-wifi: %s\n' "$*"; }

# ---------------------------------------------------------------- firmware ---
check_firmware() {
	local missing=0
	# The driver asks for wcnss.mdt and the .b00.. segments it references.
	if [ ! -f "$FW_DIR/wcnss.mdt" ]; then
		say "MISSING $FW_DIR/wcnss.mdt"
		missing=1
	fi
	if ! ls "$FW_DIR"/wcnss.b* >/dev/null 2>&1; then
		say "MISSING $FW_DIR/wcnss.b00..bNN"
		missing=1
	fi
	if [ "$missing" -eq 1 ]; then
		say "Wi-Fi cannot start without the WCNSS firmware."
		say "Debian does not ship it for msm8916 (firmware-atheros has no wcnss"
		say "files; firmware-qcom-soc only has qcom/apq8016/wcnss.mbn)."
		say "Copy wcnss.* from the stock firmware or an OpenStick image into"
		say "$FW_DIR, then reboot. See /root/WIFI-FIRMWARE-MISSING.txt."
		return 1
	fi
	say "WCNSS firmware present"
	return 0
}

# ------------------------------------------------------------------ radio ---
wait_radio() {
	local i
	for i in $(seq 1 30); do
		if ip link show "$RADIO" >/dev/null 2>&1; then
			say "$RADIO appeared after ${i}s"
			return 0
		fi
		sleep 1
	done
	say "$RADIO did not appear after 30s"
	say "diagnose with: dmesg | grep -iE 'wcnss|wcn36xx|pronto'"
	return 1
}

# ----------------------------------------------------- stable MAC for wpa ---
# Pinning a stable, connection-scoped MAC avoids the code-31 association
# rejection after a reflash, and keeps the router's lease/binding valid.
stable_mac_hint() {
	cat <<'EOF'
sp970-wifi: to avoid ASSOC-REJECT status_code=31 after a reflash, pin a stable
sp970-wifi: MAC per saved network. With wpa_supplicant, add to the network block:
sp970-wifi:     mac_addr=1        # 0=hardware MAC, 1=stable per-SSID MAC
sp970-wifi: With iw/`ip link set`, write the chosen MAC to a unit instead.
EOF
}

case "${1:-check}" in
	check)
		check_firmware || exit 0
		wait_radio || exit 0
		;;
	firmware)
		check_firmware
		;;
	radio)
		wait_radio
		;;
	mac-hint)
		stable_mac_hint
		;;
	*)
		echo "usage: $0 [check|firmware|radio|mac-hint]" >&2
		exit 2
		;;
esac
