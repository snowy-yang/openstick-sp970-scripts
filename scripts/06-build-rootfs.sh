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
#  * cloud-guest-utils supplies growpart, used once on first boot.
#  * firmware-atheros carries the WCN3660B/WCN36xx blobs the remoteproc needs.
in_chroot apt-get -y install --no-install-recommends \
	systemd systemd-sysv udev kmod \
	iproute2 iputils-ping netbase \
	openssh-server sudo ca-certificates \
	locales tzdata console-setup \
	e2fsprogs dosfstools rsync less nano \
	procps psmisc usbutils \
	iw wireless-regdb rfkill \
	nftables dnsmasq-base net-tools \
	firmware-atheros \
	cloud-guest-utils \
	zstd xz-utils vim-tiny whiptail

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
