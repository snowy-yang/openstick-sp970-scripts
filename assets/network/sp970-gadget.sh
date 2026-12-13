#!/bin/bash
#
# Bring up the SP970 USB gadget: one CDC-NCM "ethernet" function, so the host
# sees a plain USB network adapter and asks it for DHCP.
#
# NCM is preferred over RNDIS/ECM because it is supported out of the box by
# Linux, macOS and Windows 10+ (via the in-box usbncm.sys), and it carries the
# link state that RNDIS lacks.
#
# Runs before sp970-share.service; only builds the gadget, does not touch
# addressing.
set -euo pipefail

GADGET=/sys/kernel/config/usb_gadget/sp970
UDC_DIR=/sys/class/udc

# Refuse quietly when the controller is not in peripheral mode. On this board
# USB role is decided by the PM8916 USBIN block; when the stick is plugged into
# a host we are peripheral.
if [ ! -d "$UDC_DIR" ] || [ -z "$(ls -A "$UDC_DIR" 2>/dev/null)" ]; then
	echo "sp970-gadget: no UDC available, staying down"
	exit 0
fi

if [ ! -d /sys/kernel/config/usb_gadget ]; then
	modprobe libcomposite 2>/dev/null || true
	mount -t configfs none /sys/kernel/config 2>/dev/null || true
fi

if [ -d "$GADGET" ]; then
	# Reuse an existing gadget but make sure nothing stale is bound
	echo "" > "$GADGET/UDC" 2>/dev/null || true
else
	mkdir -p "$GADGET"
fi

cd "$GADGET"

# Identify as a network adapter, not as the stock 4G modem, so the host's
# drivers do not try to talk AT commands to us.
echo 0x1d6b > idVendor    # Linux Foundation
echo 0x0104 > idProduct   # Multifunction Composite Gadget
echo 0x0100 > bcdDevice
echo 0x0200 > bcdUSB

mkdir -p strings/0x409
echo "SP970"                    > strings/0x409/manufacturer
echo "SP970 USB Network Adapter" > strings/0x409/product
printf 'sp970%08x' "$(cat /etc/machine-id 2>/dev/null | tr -dc 'a-f0-9' | head -c8 || echo 0)" \
	> strings/0x409/serialnumber

mkdir -p configs/c.1
echo 250 > configs/c.1/MaxPower
mkdir -p configs/c.1/strings/0x409
echo "NCM" > configs/c.1/strings/0x409/configuration

# The network function itself
if [ ! -d functions/ncm.usb0 ]; then
	mkdir -p functions/ncm.usb0
fi
# Stable, predictable host-side identity (the host sees this MAC)
echo "02:97:70:00:00:01" > functions/ncm.usb0/host_addr 2>/dev/null || true
echo "02:97:70:00:00:02" > functions/ncm.usb0/dev_addr  2>/dev/null || true

# Link the function into the configuration
ln -sf functions/ncm.usb0 configs/c.1/ 2>/dev/null || true

# Bind to the first available controller
UDC_NAME="$(ls "$UDC_DIR" | head -1)"
echo "$UDC_NAME" > UDC

echo "sp970-gadget: bound to $UDC_NAME"
ls functions/ncm.usb0/ 2>/dev/null || true
