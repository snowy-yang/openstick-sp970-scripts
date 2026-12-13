#!/bin/bash
#
# Address the USB gadget interface and share the stick's uplink with the host.
#
# This is the "network sharing" half: usb0 gets 192.168.68.1/24, dnsmasq hands
# the host an address and DNS, and nftables masquerades the usb0 subnet onto
# whatever the stick uses for its own uplink.
#
# It is deliberately tolerant: the stick may have no uplink at all (no Wi-Fi
# configured, no cable), in which case the host still gets an address and can
# reach the stick itself - which is how you get in over SSH to configure it.
set -euo pipefail

SHARE_IF="${SHARE_IF:-usb0}"
SHARE_ADDR="${SHARE_ADDR:-192.168.68.1}"
SHARE_PREFIX="${SHARE_PREFIX:-24}"

# The NCM function's netdev name is not always "usb0"; find it by driver.
find_usb_if() {
	if [ -d "/sys/class/net/$SHARE_IF" ]; then
		echo "$SHARE_IF"
		return 0
	fi
	# Any interface whose device is the gadget's ncm function
	for n in /sys/class/net/*; do
		name="$(basename "$n")"
		[ "$name" = lo ] && continue
		if [ -e "$n/device" ] && readlink -f "$n/device" | grep -q 'usb'; then
			echo "$name"
			return 0
		fi
	done
	return 1
}

# Wait briefly for the gadget to have created its interface
IFACE=""
for _ in $(seq 1 20); do
	IFACE="$(find_usb_if || true)"
	[ -n "$IFACE" ] && break
	sleep 0.5
done
if [ -z "$IFACE" ]; then
	echo "sp970-share: no gadget interface appeared, nothing to share"
	exit 0
fi
echo "sp970-share: gadget interface is $IFACE"

ip link set "$IFACE" up
ip addr replace "$SHARE_ADDR/$SHARE_PREFIX" dev "$IFACE"

# Keep it configured if the address is lost
ip addr show dev "$IFACE" | grep -q "$SHARE_ADDR" || \
	ip addr add "$SHARE_ADDR/$SHARE_PREFIX" dev "$IFACE"

# Work out the uplink: the default route's device, excluding the gadget itself.
uplink() {
	local dev
	dev="$(ip route show default 2>/dev/null | awk -v g="$IFACE" '$0 ~ /dev/ {for(i=1;i<=NF;i++) if($i=="dev"){if($(i+1)!=g){print $(i+1); exit}}}')"
	echo "$dev"
}

UP="$(uplink || true)"

# NAT: masquerade the shared subnet onto the uplink, and allow forwarding.
# The nft template carries __IFACE__/__NET__ placeholders because the NCM
# netdev name is not guaranteed to be usb0.
nft delete table inet sp970 2>/dev/null || true
NET="$(printf '%s/%s' "$SHARE_ADDR" "$SHARE_PREFIX" | \
	awk -F'[./]' '{a=$1; b=$2; c=$3; p=$4;
		m=32-p; v=(a*16777216)+(b*65536)+(c*256)+$5;
		mask=(m==0)?0:(0xffffffff << m) & 0xffffffff;
		net=v & mask;
		printf "%d.%d.%d.%d/%d", (net>>24)&255, (net>>16)&255, (net>>8)&255, net&255, p}')"
sed -e "s|__IFACE__|$IFACE|g" -e "s|__NET__|$NET|g" \
	/usr/local/lib/sp970/sp970-share.nft | nft -f -

echo 1 > /proc/sys/net/ipv4/ip_forward

echo "sp970-share: sharing $NET via ${UP:-<no uplink yet>}"
exec /usr/sbin/dnsmasq \
	--keep-in-foreground \
	--conf-file=/etc/dnsmasq.d/sp970-usb0.conf \
	--interface="$IFACE" \
	--bind-interfaces
