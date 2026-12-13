#!/bin/bash
set -uo pipefail
cd /tmp/sp970-art/images
M=/tmp/rootmnt
sudo mkdir -p $M
sudo mount -o loop,ro sp970-rootfs.img "$M" || exit 1
echo "############ /lib/modules ############"
ls -l $M/lib/modules/ 2>/dev/null || echo "(no /lib/modules)"
echo
echo "############ does the image contain any .ko? ############"
find $M/lib/modules -name '*.ko*' 2>/dev/null | head -5
echo "count: $(find $M/lib/modules -name '*.ko*' 2>/dev/null | wc -l)"
echo
echo "############ firmware dir ############"
ls $M/lib/firmware/ 2>/dev/null | grep -iE 'wcnss|ath' | head -5 || echo "(no wcnss firmware - expected)"
echo
echo "############ the firmware note ############"
ls -l $M/root/ 2>/dev/null
echo
echo "############ /boot ############"
ls -la $M/boot/
sudo umount $M