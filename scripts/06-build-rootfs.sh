#!/bin/bash
#
# Populate and configure the Debian 13 (trixie) arm64 root filesystem for SP970.
#
#   usage: 06-build-rootfs.sh [kernel-version]
#
# Two supported environments:
#   * native arm64 (GitHub `ubuntu-24.04-arm`, or a real board): debootstrap has
#     already produced a live tree, and this just configures it.
#   * x86_64 with qemu-user-static registered in binfmt_misc (local fallback):
#     a --foreign tree is completed with `debootstrap --second-stage` first.
#
# Environment:
#   ROOT    rootfs path (default ~/sp970/debian)
#   OUT     directory holding Image.gz + msm8916-sp970.dtb (optional here)
#   MIRROR  apt mirror
set -euo pipefail

KVER="${1:-6.18.67}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${ROOT:?ROOT must be set to the debootstrap target}"
OUT="${OUT:-}"
MIRROR="${MIRROR:-https://deb.debian.org/debian}"
SECURITY="${SECURITY:-https://security.debian.org/debian-security}"

log() { printf '\n=== %s ===\n' "$*"; }
die() { echo "FATAL: $*" >&2; exit 1; }

[ -d "$ROOT" ] || die "no rootfs at $ROOT"

# sudo only when not already root (CI runs as a normal user with passwordless sudo)
if [ "$(id -u)" -eq 0 ]; then SUDO=""; else SUDO="sudo"; fi

# ------------------------------------------------- is the tree still foreign? ---
FOREIGN=0
if [ -x "$ROOT/debootstrap/debootstrap" ]; then
	log "foreign tree detected: running second stage"
	# debootstrap --second-stage needs an emulator on a non-native host
	if [ "$(uname -m)" != "aarch64" ]; then
		if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
			$SUDO apt-get install -y --no-install-recommends qemu-user-static >/dev/null 2>&1 || true
			$SUDO update-binfmts --enable qemu-aarch64 >/dev/null 2>&1 || true
		fi
		[ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ] || \
			die "qemu-aarch64 binfmt missing; cannot run aarch64 userland here"
		$SUDO cp /usr/bin/qemu-aarch64-static "$ROOT/usr/bin/" 2>/dev/null || true
	fi
	$SUDO chroot "$ROOT" /debootstrap/debootstrap --second-stage
	FOREIGN=1
fi

# ------------------------------------------------------------- apt sources ---
log "apt sources"
$SUDO tee "$ROOT/etc/apt/sources.list.d/trixie.sources" >/dev/null <<EOF
Types: deb
URIs: $MIRROR
Suites: trixie trixie-updates
Components: main contrib non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: $SECURITY
Suites: trixie-security
Components: main contrib non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
$SUDO rm -f "$ROOT/etc/apt/sources.list"

# --------------------------------------------------------------- chroot prep ---
log "prepare chroot"
MOUNTS=()
cleanup() {
	for m in $(printf '%s\n' "${MOUNTS[@]:-}" | tac); do
		[ -n "$m" ] && $SUDO umount -lf "$m" 2>/dev/null || true
	done
}
trap cleanup EXIT

for m in dev dev/pts proc sys; do
	$SUDO mkdir -p "$ROOT/$m"
	if ! mountpoint -q "$ROOT/$m"; then
		$SUDO mount --bind "/$m" "$ROOT/$m" 2>/dev/null || true
		MOUNTS+=("$ROOT/$m")
	fi
done
# /proc must be visible for maintainer scripts
mountpoint -q "$ROOT/proc" || $SUDO mount -t proc proc "$ROOT/proc"
MOUNTS+=("$ROOT/proc")

in_chroot() {
	$SUDO chroot "$ROOT" /usr/bin/env \
		DEBIAN_FRONTEND=noninteractive \
		LC_ALL=C.UTF-8 \
		"$@"
}

# ----------------------------------------------------------------- packages ---
log "apt-get update"
in_chroot apt-get -y update

log "base packages"
# Notes on deliberate choices:
#  * dnsmasq-base, not dnsmasq: the full package ships an init script that
#    binds :53 on every interface, which fights sp970-share.service.
#  * cloud-guest-utils supplies growpart. NOTE: on this board the rootfs does
#    NOT grow by itself — the partition table is fixed before boot, so the
#    image must already fit the root partition. growpart is only a safety net
#    for images flashed to a larger partition than the stock one.
in_chroot apt-get -y install --no-install-recommends \
	systemd systemd-sysv udev kmod \
	iproute2 iputils-ping netbase \
	openssh-server sudo ca-certificates \
	locales tzdata console-setup \
	e2fsprogs dosfstools rsync less nano \
	procps psmisc usbutils \
	iw wireless-regdb rfkill \
	nftables dnsmasq-base net-tools \
	cloud-guest-utils \
	zstd xz-utils vim-tiny whiptail

# WCNSS firmware: Debian does NOT ship it. Verified against the trixie archive:
# firmware-atheros has no wcnss files at all, and firmware-qcom-soc only has
# `qcom/apq8016/wcnss.mbn` — a single blob, while the msm8916 remoteproc loads
# `wcnss.mdt` plus `wcnss.b00..bNN` as requested by qcom_wcnss.c
# (WCNSS_FIRMWARE_NAME "wcnss.mdt"). So Wi-Fi cannot come up out of the box.
#
# The blobs are extracted from the device's own stock firmware or from the
# OpenStick image. Drop them in, or provide them via $WCNSS_FW_DIR and they get
# installed to /lib/firmware.
FW_DST="$ROOT/lib/firmware"
if [ -n "${WCNSS_FW_DIR:-}" ] && [ -d "${WCNSS_FW_DIR}" ]; then
	log "install WCNSS firmware from $WCNSS_FW_DIR"
	$SUDO mkdir -p "$FW_DST"
	$SUDO cp -a "$WCNSS_FW_DIR"/wcnss.* "$FW_DST"/ 2>/dev/null || true
	ls -1 "$FW_DST"/wcnss.* 2>/dev/null | sed 's/^/  /'
elif ls "$FW_DST"/wcnss.mdt >/dev/null 2>&1; then
	log "WCNSS firmware already present"
else
	log "WARNING: no wcnss.mdt in the image — Wi-Fi will not start"
	# /root only exists after the account step below, so make sure it does.
	$SUDO mkdir -p "$ROOT/root"
	$SUDO chmod 700 "$ROOT/root"
	$SUDO tee -a "$ROOT/root/WIFI-FIRMWARE-MISSING.txt" >/dev/null <<'EOF'
The WCNSS firmware is NOT included in this image.

mainline's msm8916 remoteproc loads "wcnss.mdt" (+ wcnss.b00..bNN) from
/lib/firmware, and Debian does not ship those files for this chipset:

  firmware-atheros   -> no wcnss files
  firmware-qcom-soc  -> only qcom/apq8016/wcnss.mbn (wrong format/layout)

How to fix, either:
  1. copy the wcnss.* files from the device's stock firmware, or from an
     OpenStick release image, into /lib/firmware/ as root, then
     `systemctl restart sp970-wifi-probe` (or reboot); or
  2. build the image with WCNSS_FW_DIR=<dir containing wcnss.*> set, which
     installs them automatically.

Without these files the radio never starts, there is no wlan0, and the USB
network share has no uplink (the host still gets 192.168.68.x and can SSH in).
EOF
	echo "   (a note explaining this was written to /root/WIFI-FIRMWARE-MISSING.txt)"
fi

log "locale + timezone"
in_chroot bash -c 'sed -i "s/^# *en_US.UTF-8/en_US.UTF-8/" /etc/locale.gen; locale-gen >/dev/null'
in_chroot ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime

# --------------------------------------------------------------- kernel bits ---
if [ -n "$OUT" ] && [ -f "$OUT/Image.gz" ]; then
	log "install kernel + dtb into /boot"
	$SUDO install -d "$ROOT/boot"
	$SUDO install -m644 "$OUT/Image.gz"          "$ROOT/boot/Image.gz"
	$SUDO install -m644 "$OUT/msm8916-sp970.dtb"  "$ROOT/boot/msm8916-sp970.dtb"
	if [ -f "$OUT/sp970-kernel-dtb" ]; then
		$SUDO install -m644 "$OUT/sp970-kernel-dtb" "$ROOT/boot/sp970-kernel-dtb"
	fi
	# A note the board owner will actually find
	$SUDO tee "$ROOT/boot/README" >/dev/null <<EOF
SP970 boot files (kernel $KVER)

  Image.gz            compressed arm64 kernel
  msm8916-sp970.dtb   SP970 device tree
  sp970-kernel-dtb    Image.gz + dtb concatenated (Qualcomm boot convention)

The flashable boot image is built from these by scripts/09-pack-images.sh.
Root is expected on /dev/mmcblk0p20; no initramfs is used on this board.
EOF

	# /lib/modules must match the kernel that boots, or nothing =m loads.
	# The board has no initramfs to fix this later, so install it here.
	#
	# usrmerge trap: on Debian 13 /lib is a symlink to usr/lib. The module tar
	# therefore holds a bare "<release>/..." tree, not a leading "lib/" member
	# (see 04-build-kernel.sh) — extracting a `lib/` member would replace the
	# symlink with a real directory and break /usr/bin/env, i.e. the userland.
	# That is exactly how an earlier attempt died with
	#   chroot: failed to run command '/usr/bin/env': No such file or directory
	if [ -f "$OUT/modules-${KVER}.tar" ]; then
		MK="$ROOT/usr/lib/modules"
		log "install kernel modules into $MK"
		$SUDO mkdir -p "$MK"
		$SUDO tar -C "$MK" --no-same-owner -xf "$OUT/modules-${KVER}.tar"
		REL="$(ls -1 "$MK" 2>/dev/null | head -1)"
		echo "  release: ${REL:-<none>}"
		[ -n "$REL" ] && echo "  modules: $(find "$MK/$REL" -name '*.ko*' | wc -l) objects"
		if [ -L "$ROOT/lib" ] && [ -x "$ROOT/usr/bin/env" ]; then
			echo "  usrmerge layout: intact (/lib -> usr/lib, /usr/bin/env present)"
		else
			log "ERROR: usrmerge layout damaged; the image would not boot"
			exit 1
		fi
	elif [ -f "$OUT/sp970-kernel-dtb" ]; then
		log "WARNING: modules-${KVER}.tar missing - /lib/modules will be empty"
	fi
else
	log "no OUT set: kernel files not installed into /boot (rootfs-only build)"
fi

# ------------------------------------------------------------- base identity ---
log "hostname, hosts, fstab, machine-id"
$SUDO tee "$ROOT/etc/hostname" >/dev/null <<'EOF'
sp970
EOF
$SUDO tee "$ROOT/etc/hosts" >/dev/null <<'EOF'
127.0.0.1	localhost
127.0.1.1	sp970

::1		localhost ip6-localhost ip6-loopback
ff02::1		ip6-allnodes
ff02::2		ip6-allrouters
EOF

# PARTUUID-free fstab: the root device is given on the kernel command line, and
# the board has no separate /boot partition, so only a tmpfs is worth listing.
$SUDO tee "$ROOT/etc/fstab" >/dev/null <<'EOF'
# SP970: root is mounted from the kernel command line (root=/dev/mmcblk0p20)
proc	/proc	proc	defaults	0	0
tmpfs	/tmp	tmpfs	defaults,nosuid,nodev	0	0
EOF

# Fresh machine-id so every flashed board is distinct
$SUDO rm -f "$ROOT/etc/machine-id"
$SUDO touch "$ROOT/etc/machine-id"

log "accounts"
in_chroot bash -c '
	set -e
	# Community convention for OpenStick images is user/user with password 1.
	# The stick is headless, so root must be usable too.
	printf "root:1\n" | chpasswd
	id user >/dev/null 2>&1 || useradd -m -s /bin/bash -G sudo user
	printf "user:1\n" | chpasswd
'

log "ssh: allow password login for the initial setup"
in_chroot bash -c '
	set -e
	sed -i "s/^#*PasswordAuthentication.*/PasswordAuthentication yes/" /etc/ssh/sshd_config
	sed -i "s/^#*PermitRootLogin.*/PermitRootLogin yes/" /etc/ssh/sshd_config
	# A headless stick with no display needs this to come up on its own
	systemctl enable ssh.service
	systemctl enable systemd-networkd.service
	systemctl set-default multi-user.target
'

log "rootfs size: $($SUDO du -sh "$ROOT" | cut -f1)"
echo "stage2 complete"
