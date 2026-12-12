#!/usr/bin/env bash
# Spire OS download gives 0 KB / ERR_INVALID_RESPONSE: check the file, put its permissions and security labels right,
# then test the link the way a browser does. Only fixes permissions and labels: never deletes or rebuilds anything.
#   Run:  sudo bash fix-download.sh
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
if [ -d /mnt/launchpad-data ]; then DATA=/mnt/launchpad-data/sk-os; else DATA=/srv/sk-os; fi
PUB=$DATA/public; U=https://auth.chausima.com/sk-os/sk-os-latest-amd64.iso
echo "== disk space"; df -h "$DATA" | tail -1 | awk '{print "   "$4" free of "$2" ("$5" used)"}'
echo; echo "== the file"
real=$(readlink -f "$PUB/sk-os-latest-amd64.iso" 2>/dev/null)
if [ -z "$real" ] || [ ! -f "$real" ]; then echo "   the 'latest' link points at nothing: $(readlink "$PUB/sk-os-latest-amd64.iso")"; ls -la "$PUB"; exit 1; fi
size=$(stat -c %s "$real"); echo "   $(basename "$real"): $size bytes ($((size/1048576)) MB)"
[ "$size" -lt 100000000 ] && echo "   THAT'S TOO SMALL - the last build didn't finish properly. It needs building again."
echo "   start of file looks like an ISO: $(dd if="$real" bs=1 skip=32769 count=5 2>/dev/null | grep -c CD001 | sed 's/1/yes/;s/0/NO/')"
echo; echo "== putting permissions and labels right"
chmod 755 "$DATA" "$PUB"; find "$PUB" -maxdepth 1 -type f -exec chmod 644 {} +
if command -v selinuxenabled >/dev/null && selinuxenabled; then
  chcon -R -t httpd_sys_content_t "$PUB" && chcon -h -t httpd_sys_content_t "$PUB"/*latest* 2>/dev/null
  echo "   label now: $(ls -Z "$real" | awk '{print $1}')"
fi
sudo -u caddy head -c 16 "$real" >/dev/null 2>&1 && echo "   the web server can read it" || echo "   the web server can NOT read it"
echo; echo "== what a browser gets"
curl -sI "$U" | grep -iE '^(HTTP|content-length|content-type|content-disposition|content-encoding|transfer-encoding)' | sed 's/^/   /'
echo "   (the file is $size bytes - content-length should match)"
r=$(curl -s -o /dev/null -r 0-1048575 -w '%{http_code} %{size_download}' "$U"); echo "   first 1 MB: answer $r bytes"
r=$(curl -s -o /dev/null --max-time 15 -w '%{http_code} %{size_download}' "$U"); echo "   15 seconds of downloading: answer $r bytes"
echo; echo "== checksum (about 30 seconds)"
want=$(cut -d' ' -f1 "$real.sha256" 2>/dev/null); got=$(sha256sum "$real" | cut -d' ' -f1)
[ "$want" = "$got" ] && echo "   matches" || echo "   DOESN'T MATCH (saved ${want:0:12}…, file ${got:0:12}…)"
echo; echo "== web server errors and security blocks (last 30 minutes)"
journalctl -u caddy --since "30 min ago" --no-pager 2>/dev/null | grep -iE 'sk-os|\.iso' | grep -iE 'error|denied|fail' | tail -5 | cut -c1-240 | sed 's/^/   /'
ausearch -m avc -ts recent 2>/dev/null | grep -iE 'iso|sk-os' | tail -3 | cut -c1-240 | sed 's/^/   /'
echo; echo "== the route"; awk '/# sk-os-route/{f=1} f{print "   " $0} f&&/^\t}/{exit}' /etc/caddy/Caddyfile
echo; echo "done"
