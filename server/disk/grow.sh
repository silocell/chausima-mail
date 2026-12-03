#!/usr/bin/env bash
# Grows HEH-Live's main disk (/) to use the whole boot volume. First make the boot volume bigger in Oracle
# (Block Storage -> Boot Volumes -> HEH-Live (Boot Volume) -> Edit -> size), then run this.
# Uses Oracle's own tool, oci-growfs, which works while everything keeps running: it grows the partition,
# then the LVM volume, then the XFS filesystem. Nothing is deleted or moved. Costs nothing (same volume).
#   Run:  sudo bash grow.sh
set -u
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
echo "== BEFORE"; df -h / | tail -1
echo; lsblk -o NAME,SIZE,TYPE,MOUNTPOINT | grep -v loop
echo; vgs 2>/dev/null
# After the boot volume is made bigger in Oracle, Linux has to look at the disk again to see the new size.
echo; echo "== asking Linux to re-read the disk size"
dd iflag=direct if=/dev/sda of=/dev/null count=1 status=none 2>/dev/null
[ -w /sys/class/block/sda/device/rescan ] && echo 1 > /sys/class/block/sda/device/rescan
sleep 2; echo "disk is now: $(lsblk -dno SIZE /dev/sda)"
G=/usr/libexec/oci-growfs
if [ ! -x "$G" ]; then echo; echo "oci-growfs isn't on this server - tell Claude (nothing was changed)."; exit 1; fi
echo; echo "== growing (Oracle's oci-growfs)"
"$G" -y 2>&1 | tail -15
echo; echo "== AFTER"; df -h / | tail -1
