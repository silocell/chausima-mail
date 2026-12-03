#!/usr/bin/env bash
# Frees space on HEH-Live's main disk (/), which was 96% full on 3 Dec 2026.
# Only clears things that are rebuilt or re-downloaded by themselves: the system journal over 200 MB,
# the package cache, Docker build cache, Docker image layers no image uses ("dangling"), rotated logs
# older than 30 days, and container logs over 500 MB (emptied, not deleted).
# NEVER touches databases, mail, the Suite, uploads, home folders or running containers.
#   Run:  sudo bash clean.sh
set -u
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
before=$(df --output=avail -B1M / | tail -1)
echo "BEFORE: $(df -h / | tail -1)"
echo; echo "== biggest folders on the main disk"
du -xh --max-depth=3 / 2>/dev/null | sort -rh | head -20
echo; echo "== Docker"; docker system df

echo; echo "== cleaning"
journalctl --vacuum-size=200M 2>&1 | tail -1
dnf clean all >/dev/null 2>&1 && echo "package cache: cleared"
docker builder prune -f 2>/dev/null | tail -1
docker image prune -f 2>/dev/null | tail -1
find /var/log -type f \( -name '*.gz' -o -name '*-20[0-9][0-9][0-9][0-9][0-9][0-9]' \) -mtime +30 -print -delete 2>/dev/null | wc -l | sed 's/^/old rotated logs removed: /'
for f in $(find /var/lib/docker/containers -name '*-json.log' -size +500M 2>/dev/null); do
  echo "emptied container log: $f ($(du -h "$f" | cut -f1))"; truncate -s 0 "$f"
done

after=$(df --output=avail -B1M / | tail -1)
echo; echo "AFTER:  $(df -h / | tail -1)"
echo "freed about $(( (after - before) )) MB"
echo; echo "== images no container uses (NOT removed - tell Claude if you want these gone too)"
docker images --format '{{.Repository}}:{{.Tag}} {{.Size}} {{.ID}}' | while read -r name size id; do
  docker ps -a --format '{{.Image}}' | grep -q -e "^$name$" -e "^${id}" || echo "  $name $size"
done
