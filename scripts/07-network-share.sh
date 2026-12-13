#!/bin/bash
#
# USB network sharing for the SP970 Debian image.
#
# Turns the stick into a USB Ethernet adapter for the host it is plugged into:
# the host gets the configuration reflex (USB CDC-NCM, DHCP), the stick gives
# the host a routable address and NATs it out through whatever uplink the stick
# itself has (Wi-Fi, or a wired/USB uplink). This is the "network sharing"
# feature, not a cellular data path - no modem involved.
#
# Layout:
#   host  <-- USB NCM -->  usb0 on the stick = 192.168.68.1/24
#                         dnsmasq serves DHCP + DNS to the host
#                         nftables masquerades the usb0 subnet onto the uplink
#
# The address matches the OpenStick community convention (192.168.68.1), so
# existing docs and the host-side instructions still apply.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${ROOT:-$HOME/sp970/debian}"
ASSETS="$HERE/../assets/network"
log() { printf '\n=== %s ===\n' "$*"; }

[ -d "$ROOT" ] || { echo "no rootfs at $ROOT" >&2; exit 1; }

log "install gadget + NAT assets"
sudo install -d "$ROOT/usr/local/lib/sp970"
sudo install -m755 "$ASSETS/sp970-gadget.sh"      "$ROOT/usr/local/lib/sp970/sp970-gadget.sh"
sudo install -m755 "$ASSETS/sp970-share.sh"       "$ROOT/usr/local/lib/sp970/sp970-share.sh"
sudo install -m644 "$ASSETS/sp970-share.nft"      "$ROOT/usr/local/lib/sp970/sp970-share.nft"
sudo install -m644 "$ASSETS/sp970-usb-gadget.service" "$ROOT/etc/systemd/system/sp970-usb-gadget.service"
sudo install -m644 "$ASSETS/sp970-share.service"      "$ROOT/etc/systemd/system/sp970-share.service"

log "dnsmasq config for usb0"
sudo install -d "$ROOT/etc/dnsmasq.d"
sudo install -m644 "$ASSETS/sp970-usb0-dnsmasq.conf" "$ROOT/etc/dnsmasq.d/sp970-usb0.conf"

log "networkd/fstab identity for the eMMC root"
sudo tee "$ROOT/etc/hostname" >/dev/null <<'EOF'
sp970
EOF
sudo tee "$ROOT/etc/hosts" >/dev/null <<'EOF'
127.0.0.1	localhost
127.0.1.1	sp970

::1		localhost ip6-localhost ip6-loopback
ff02::1		ip6-allnodes
ff02::2		ip6-allrouters
EOF

log "enable units inside the chroot"
sudo chroot "$ROOT" /bin/bash -c '
	set -e
	systemctl enable sp970-usb-gadget.service
	systemctl enable sp970-share.service
	# dnsmasq is started by sp970-share.service with an explicit config;
	# the distro unit would bind all interfaces, so keep it disabled.
	systemctl disable dnsmasq.service 2>/dev/null || true
	systemctl enable ssh.service
	systemctl enable systemd-networkd.service
	systemctl set-default multi-user.target
'

log "default root account and first-boot resize"
# The community image ships user/user with password 1; keep that convention but
# also make root usable, since the stick is headless.
sudo chroot "$ROOT" /bin/bash -c '
	set -e
	printf "root:1\n" | chpasswd
	id user >/dev/null 2>&1 || useradd -m -s /bin/bash -G sudo user
	printf "user:1\n" | chpasswd
'
sudo install -m755 "$ASSETS/sp970-firstboot.sh" "$ROOT/usr/local/lib/sp970/sp970-firstboot.sh"
sudo install -m644 "$ASSETS/sp970-firstboot.service" "$ROOT/etc/systemd/system/sp970-firstboot.service"
sudo chroot "$ROOT" systemctl enable sp970-firstboot.service

echo
echo "network sharing installed"
echo "  stick usb0 : 192.168.68.1/24 (DHCP: 192.168.68.2-199)"
echo "  host       : gets its address over NCM, gateway 192.168.68.1"
