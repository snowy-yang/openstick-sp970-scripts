#!/bin/bash
#
# USB network sharing for the SP970 Debian image.
#
# The stick becomes a USB Ethernet adapter for the host it is plugged into:
# the host gets DHCP over USB CDC-NCM, and the stick NATs that subnet onto its
# own uplink (Wi-Fi). This is the requested "network sharing" feature.
#
#   host  <-- USB NCM -->  usb0 = 192.168.68.1/24
#                          dnsmasq serves DHCP + DNS to the host
#                          nftables masquerades usb0 onto the uplink
#
# 192.168.68.1 follows the OpenStick community convention so existing
# host-side instructions still apply.
#
# No cellular modem is involved anywhere here.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${ROOT:?ROOT must be set to the populated rootfs}"
ASSETS="$HERE/../assets/network"

if [ "$(id -u)" -eq 0 ]; then SUDO=""; else SUDO="sudo"; fi
log() { printf '\n=== %s ===\n' "$*"; }
die() { echo "FATAL: $*" >&2; exit 1; }

[ -d "$ROOT" ] || die "no rootfs at $ROOT"
[ -d "$ASSETS" ] || die "no assets at $ASSETS"

log "install gadget, sharing and Wi-Fi helpers"
$SUDO install -d "$ROOT/usr/local/lib/sp970"
for f in sp970-gadget.sh sp970-share.sh sp970-firstboot.sh sp970-wifi-check.sh; do
	$SUDO install -m755 "$ASSETS/$f" "$ROOT/usr/local/lib/sp970/$f"
done
$SUDO install -m644 "$ASSETS/sp970-share.nft" "$ROOT/usr/local/lib/sp970/sp970-share.nft"

for u in sp970-usb-gadget.service sp970-share.service sp970-firstboot.service sp970-wifi-check.service; do
	$SUDO install -m644 "$ASSETS/$u" "$ROOT/etc/systemd/system/$u"
done

log "dnsmasq config for the shared interface"
$SUDO install -d "$ROOT/etc/dnsmasq.d"
$SUDO install -m644 "$ASSETS/sp970-usb0-dnsmasq.conf" "$ROOT/etc/dnsmasq.d/sp970-usb0.conf"

log "network identity"
$SUDO tee "$ROOT/etc/systemd/network/10-sp970-usb0.network" >/dev/null <<'EOF'
# The shared USB adapter is configured by sp970-share.sh, not by networkd:
# its name depends on the NCM function and its address must be applied before
# dnsmasq starts. Keep networkd away from it.
[Match]
Name=usb* veth* nm-usb*

[Link]
Unmanaged=yes
EOF

log "enable units inside the chroot"
$SUDO chroot "$ROOT" /bin/bash -c '
	set -e
	systemctl enable sp970-usb-gadget.service
	systemctl enable sp970-share.service
	systemctl enable sp970-wifi-check.service
	systemctl enable sp970-firstboot.service
	# dnsmasq ships its own unit that binds :53 on every interface; the share
	# unit runs its own instance with --bind-interfaces instead.
	systemctl disable dnsmasq.service 2>/dev/null || true
	systemctl enable ssh.service
	systemctl set-default multi-user.target
'

log "root account and initial credentials"
# Community convention is user/user with password 1; root must also work,
# because the board is headless and the first login is often over USB.
$SUDO chroot "$ROOT" /bin/bash -c '
	set -e
	printf "root:1\n" | chpasswd
	id user >/dev/null 2>&1 || useradd -m -s /bin/bash -G sudo user
	printf "user:1\n" | chpasswd
'

log "systemd drop-in: keep SSH reachable over Wi-Fi"
$SUDO mkdir -p "$ROOT/etc/systemd/system/ssh.service.d"
$SUDO tee "$ROOT/etc/systemd/system/ssh.service.d/sp970.conf" >/dev/null <<'EOF'
# Wi-Fi is the only way back in if the USB gadget is ever torn down, so sshd
# must not depend on the USB interface coming up.
[Unit]
After=network.target network-online.target
Wants=network-online.target
EOF

cat <<'EOF'

network sharing installed
  stick : usb0 / the NCM interface  = 192.168.68.1/24
          DHCP pool                 = 192.168.68.2 - 192.168.68.199
          DNS                       = 192.168.68.1
  host  : plug in, gets an address, gateway 192.168.68.1
  uplink: the stick's own Wi-Fi (needs WCNSS firmware, see WIFI-FIRMWARE-MISSING.txt)

  If the host has no uplink through the stick, it can still reach
  192.168.68.1 to configure Wi-Fi.
EOF
