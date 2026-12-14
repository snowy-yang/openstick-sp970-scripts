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

# firmware-qcom-soc provides qcom/apq8016/wcnss.mbn: a *combined* MDT that
# serves as this board's WCNSS firmware once installed under the requested
# name (see the firmware section below). It also carries the WLAN NV blob.
# ~92 MB installed, but it is the difference between having Wi-Fi and not.
in_chroot apt-get -y install --no-install-recommends firmware-qcom-soc

# ---------------------------------------------------------------- firmware ---
#
# Wi-Fi firmware, and why this works without vendor blobs.
#
# qcom_wcnss.c asks for "wcnss.mdt" (WCNSS_FIRMWARE_NAME). Debian ships no such
# file — but firmware-qcom-soc carries qcom/apq8016/wcnss.mbn, and that file is
# a *combined* MDT: every PT_LOAD segment lies inside the file, so
# qcom_mdt_bins_are_split() returns false and __qcom_mdt_load() copies the
# segments straight out of that one file. The driver never looks for
# wcnss.b00..bNN in that case. (Verified by parsing its ELF program headers:
# 12 segments, all p_offset+p_filesz <= filesize.)
#
# So the whole problem is the *name*. We install the blob at the default path
# under both names:
#   wcnss.mdt          what the remoteproc firmware loader requests
#   wcnss.b00..b03     identical copies, so a split-style fallback also works
#
# Doing it by filename rather than via the devicetree "firmware-name" property
# is deliberate: qcom_wcnss reads that property from the wcnss node, and
# wcn36xx reads the *same* property from the same node to locate the WLAN NV
# file. One property cannot point at both blobs, so overriding it in the DT
# would break one of the two.
FW_DST="$ROOT/lib/firmware"
SBC_MDT="/usr/lib/firmware/qcom/apq8016/wcnss.mbn"

if [ -n "${WCNSS_FW_DIR:-}" ] && [ -d "${WCNSS_FW_DIR}" ]; then
	log "install WCNSS firmware from $WCNSS_FW_DIR (vendor blobs override)"
	$SUDO mkdir -p "$FW_DST"
	$SUDO cp -a "$WCNSS_FW_DIR"/wcnss.* "$FW_DST"/ 2>/dev/null || true
	ls -1 "$FW_DST"/wcnss.* 2>/dev/null | sed 's/^/  /'
elif [ -f "$ROOT$SBC_MDT" ]; then
	log "install combined-MDT WCNSS firmware from firmware-qcom-soc"
	$SUDO mkdir -p "$FW_DST"
	# Primary name the remoteproc actually requests
	$SUDO cp -f "$ROOT$SBC_MDT" "$FW_DST/wcnss.mdt"
	# Keep split-style names as hard links: harmless for the combined path, it
	# covers a future kernel that takes the split branch, and hard links add no
	# real space (each copy would be another 4 MiB on a 4 GiB eMMC).
	for i in 00 01 02 03; do
		$SUDO ln -f "$FW_DST/wcnss.mdt" "$FW_DST/wcnss.b$i" 2>/dev/null || true
	done
	echo "  $FW_DST/wcnss.mdt  ($(stat -c %s "$ROOT$SBC_MDT") bytes, combined MDT)"
	echo "  wcnss.b00..b03 are hard links to it"
else
	log "WARNING: no WCNSS firmware found — Wi-Fi will not start"
	$SUDO mkdir -p "$ROOT/root"
	$SUDO chmod 700 "$ROOT/root"
	$SUDO tee -a "$ROOT/root/WIFI-FIRMWARE-MISSING.txt" >/dev/null <<'EOF'
The WCNSS firmware is NOT included in this image.

The expected file is /lib/firmware/wcnss.mdt. Debian's firmware-qcom-soc
package normally provides qcom/apq8016/wcnss.mbn, which is a combined MDT and
works when installed under that name; the package appears to be missing here.

How to fix, either:
  1. install firmware-qcom-soc, then
       cp /usr/lib/firmware/qcom/apq8016/wcnss.mbn /lib/firmware/wcnss.mdt
     and reboot; or
  2. build the image with WCNSS_FW_DIR=<dir containing wcnss.*> set.

Without this file the radio never starts, there is no wlan0, and the USB
network share has no uplink (the host still gets 192.168.68.x and can SSH in).
EOF
	echo "   (explanation written to /root/WIFI-FIRMWARE-MISSING.txt)"
fi

# WLAN NV calibration.
#
# wcn36xx defaults to "wlan/prima/WCNSS_qcom_wlan_nv.bin" and treats a failure
# as fatal for that load step. Debian only ships the board-generic
# WCNSS_qcom_wlan_nv_sbc.bin from apq8016, so install it at the default path.
# It is a calibration reference, not per-unit data; if a board misbehaves, the
# per-unit file from the stock persist partition can replace it.
NV_SRC="$ROOT/usr/lib/firmware/qcom/apq8016/WCNSS_qcom_wlan_nv_sbc.bin"
NV_DST="$FW_DST/wlan/prima/WCNSS_qcom_wlan_nv.bin"
if [ -f "$NV_SRC" ]; then
	log "install WLAN NV calibration"
	$SUDO install -d "$FW_DST/wlan/prima"
	$SUDO cp -f "$NV_SRC" "$NV_DST"
	echo "  $NV_DST ($(stat -c %s "$NV_SRC") bytes, board-generic)"
else
	# Non-fatal: report it, the radio may still associate with default NV.
	log "NOTE: no WCNSS_qcom_wlan_nv_sbc.bin; NV left at driver default"
fi

log "firmware inventory"
ls -l "$FW_DST"/wcnss.* "$FW_DST/wlan/prima/"* 2>/dev/null | sed 's/^/  /'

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
