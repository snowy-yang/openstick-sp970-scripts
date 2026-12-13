#!/bin/bash
set -uo pipefail
cd /tmp/sp970-art/images
IMG=sp970-rootfs.img
M=/tmp/rootmnt
sudo rm -rf $M && sudo mkdir -p $M
sudo mount -o loop,ro "$IMG" "$M" || { echo "MOUNT FAILED"; exit 1; }
echo "############ identity ############"
echo "debian_version: $(cat $M/etc/debian_version)"
echo "hostname: $(cat $M/etc/hostname)"
echo "release: $(cat $M/etc/os-release 2>/dev/null | grep PRETTY)"
echo
echo "############ kernel in /boot ############"
ls -l $M/boot/ 2>/dev/null
echo
echo "############ enabled systemd units ############"
find $M/etc/systemd/system -maxdepth 2 -name '*.wants' -type d | while read d; do
  ls "$d" | sed "s|^|  $(basename $(dirname $d))/|"
done | sort -u | grep -iE 'sp970|ssh|network' | head -20
echo
echo "############ sp970 units present ############"
ls -1 $M/etc/systemd/system/sp970* 2>/dev/null
echo
echo "############ sp970 assets installed ############"
ls -l $M/usr/local/lib/sp970/ 2>/dev/null
sudo umount $M