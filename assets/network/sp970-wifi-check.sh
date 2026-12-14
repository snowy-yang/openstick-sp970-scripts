#!/bin/bash
#
# Wi-Fi helpers for the SP970.
#
# Three jobs, all learned from looking at the actual driver code rather than
# trusting the packaging:
#
#  1. Confirm the WCNSS firmware is where the remoteproc expects it. The
#     requested name is "wcnss.mdt" (qcom_wcnss.c), and Debian has no such
#     file — but qcom/apq8016/wcnss.mbn is a *combined* MDT, so installing it
#     under that name is sufficient (all segments live inside the one file).
#
#  2. Confirm the WLAN NV calibration exists at the driver's default path
#     (wlan/prima/WCNSS_qcom_wlan_nv.bin). Missing NV makes wcn36xx fail its
#     NV download.
#
#  3. Warn about the MAC trap. A reflash can change the MAC, and a router with
#     MAC binding then rejects association with `ASSOC-REJECT status_code=31`.
#     Wi-Fi is the only way back in when the USB gadget is down, so this matters.
set -euo pipefail

FW_DIR="${FW_DIR:-/lib/firmware}"
RADIO="${SP970_WIFI_IFACE:-wlan0}"

say() { printf 'sp970-wifi: %s\n' "$*"; }

# ---------------------------------------------------------------- firmware ---
check_firmware() {
	local missing=0

	if [ -f "$FW_DIR/wcnss.mdt" ]; then
		say "wcnss.mdt present ($(stat -c %s "$FW_DIR/wcnss.mdt") bytes)"
	else
		say "MISSING $FW_DIR/wcnss.mdt"
		missing=1
	fi

	if [ "$missing" -eq 1 ]; then
		say "Wi-Fi cannot start without it. Fix, either:"
		say "  apt install firmware-qcom-soc"
		say "  cp /usr/lib/firmware/qcom/apq8016/wcnss.mbn /lib/firmware/wcnss.mdt"
		say "or rebuild the image with WCNSS_FW_DIR=<dir with wcnss.*>."
		say "More detail: /root/WIFI-FIRMWARE-MISSING.txt"
		return 1
	fi

	# The NV calibration: warn only, the radio can still try with defaults.
	if [ -f "$FW_DIR/wlan/prima/WCNSS_qcom_wlan_nv.bin" ]; then
		say "WLAN NV present"
	else
		say "NOTE: no wlan/prima/WCNSS_qcom_wlan_nv.bin (NV download may fail)"
	fi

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

# --------------------------------------------------- stable MAC for wpa ---
stable_mac_hint() {
	cat <<'EOF'
sp970-wifi: to avoid ASSOC-REJECT status_code=31 after a reflash, pin a stable
sp970-wifi: MAC per saved network. With wpa_supplicant, add to the network block:
sp970-wifi:     mac_addr=1        # 0=hardware MAC, 1=stable per-SSID MAC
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
