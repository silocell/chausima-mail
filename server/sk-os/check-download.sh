#!/usr/bin/env bash
# Why doesn't the Spire OS download work? Read-only: shows the files, their permissions and security labels, what
# the web server answers for the download link, and the web server's own errors about it. Changes nothing.
#   Run:  sudo bash check-download.sh
if [ -d /mnt/launchpad-data ]; then DATA=/mnt/launchpad-data/sk-os; else DATA=/srv/sk-os; fi
PUB=$DATA/public; U=https://auth.chausima.com/sk-os
echo "== the files ($PUB)"
ls -laZ "$PUB" 2>/dev/null | head -20 || ls -la "$PUB"
for f in "$PUB"/sk-os-latest-amd64.iso "$PUB"/spire-os-latest-amd64.iso; do
  [ -L "$f" ] && echo "   $(basename $f) -> $(readlink "$f")  (target $( [ -e "$f" ] && echo exists || echo MISSING))"
done
echo; echo "== can the web server's user read it?"
f=$(readlink -f "$PUB/sk-os-latest-amd64.iso" 2>/dev/null)
[ -n "$f" ] && sudo -u caddy head -c 16 "$f" >/dev/null 2>&1 && echo "   caddy can read $(basename "$f")" || echo "   caddy can NOT read it"
namei -l "$f" 2>/dev/null | tail -n +2 | sed 's/^/   /'
echo; echo "== what the link answers (first 1 KB only)"
curl -s -o /dev/null -r 0-1023 -D - "$U/sk-os-latest-amd64.iso" | sed 's/^/   /' | head -20
echo "   status.json: $(curl -s $U/status.json | tr -d '\n' | head -c 200)"
echo; echo "== the web server's errors about it (last hour)"
journalctl -u caddy --since "1 hour ago" --no-pager 2>/dev/null | grep -iE 'sk-os|\.iso|permission|denied' | tail -8 | cut -c1-260 | sed 's/^/   /'
echo; echo "== security blocks (SELinux) about it (last hour)"
ausearch -m avc -ts recent 2>/dev/null | grep -iE 'iso|sk-os' | tail -4 | cut -c1-260 | sed 's/^/   /'
echo; echo "== the route in the web server's settings"
awk '/# sk-os-route/{f=1} f{print "   " $0} f&&/^\t}/{exit}' /etc/caddy/Caddyfile
echo; echo "done (nothing was changed)"
