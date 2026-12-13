#!/bin/bash
#
# Stage 1 of the Debian 13 (trixie) arm64 root filesystem.
#
#   usage: 03-debootstrap.sh [mirror-url]
#
# Runs the *first* debootstrap stage on this (x86_64) host: it only downloads
# and unpacks the .deb archives, so no aarch64 execution happens yet. Stage 2
# (apt-get install against the real system) is done under qemu in 04-build-rootfs.sh.
#
# --foreign is required because we are cross-building; the tree is not usable
# until stage 2 has run.
set -euo pipefail

MIRROR="${1:-https://mirrors.ustc.edu.cn/debian}"
SUITE="trixie"
ROOT="${ROOT:-$HOME/sp970/debian}"
LOG="${LOG:-$HOME/sp970/logs/debootstrap.log}"

mkdir -p "$HOME/sp970/logs"

echo "mirror : $MIRROR"
echo "suite  : $SUITE"
echo "root   : $ROOT"

sudo rm -rf "$ROOT"
mkdir -p "$ROOT"

sudo debootstrap \
	--arch=arm64 \
	--foreign \
	--variant=minbase \
	--components=main,contrib,non-free-firmware \
	"$SUITE" "$ROOT" "$MIRROR" > "$LOG" 2>&1

echo "stage1 done"
echo "suite in tree: $(cat "$ROOT/etc/debian_version" 2>/dev/null || echo '?')"
du -sh "$ROOT"
