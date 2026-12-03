#!/usr/bin/env bash
# Grows HEH-Live's main disk (/) to use the whole boot volume (47 GB in Oracle, but / was only 30 GB).
# Uses Oracle's own tool, oci-growfs, which works while everything keeps running: it grows the partition,
# then the LVM volume, then the XFS filesystem. Nothing is deleted or moved. Costs nothing (same volume).
#   Run:  sudo bash grow.sh
set -u
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
echo "== BEFORE"; df -h / | tail -1
echo; lsblk -o NAME,SIZE,TYPE,MOUNTPOINT | grep -v loop
echo; vgs 2>/dev/null
G=/usr/libexec/oci-growfs
if [ ! -x "$G" ]; then echo; echo "oci-growfs isn't on this server - tell Claude (nothing was changed)."; exit 1; fi
echo; echo "== growing (Oracle's oci-growfs)"
"$G" -y 2>&1 | tail -15
echo; echo "== AFTER"; df -h / | tail -1
