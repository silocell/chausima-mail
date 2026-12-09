#!/usr/bin/env bash
# SK Gallery: posted SK Code games, kept on HEH-Live (see gallery.py).
#   sudo bash install.sh
# - the service runs as its own user, on 127.0.0.1:8745, with the games on the data disk
# - Caddy sends https://auth.chausima.com/sk-gallery/... to it (validated before reload; put back if it fails)
# - the sign-in key is copied from Supabase's settings, never printed
# Safe to re-run. Never reloads the firewall.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
L=/usr/local/lib/sk-gallery; E=/etc/sk-gallery/env; SB=/home/opc/supabase
say() { echo "== $*"; }

say "where the games are kept"
if [ -d /mnt/launchpad-data ]; then DATA=/mnt/launchpad-data/sk-gallery; else DATA=/srv/sk-gallery; fi
id skgallery >/dev/null 2>&1 || useradd --system --no-create-home --shell /sbin/nologin skgallery
mkdir -p "$DATA/files" "$DATA/thumbs" $L /etc/sk-gallery
chown -R skgallery:skgallery "$DATA"; chmod 750 "$DATA"
install -m 644 "$HERE/gallery.py" $L/gallery.py
echo "games folder: $DATA ($(df -h --output=avail "$DATA" | tail -1 | tr -d ' ') free)"

say "sign-in key (copied, not shown)"
val() {
  local v=""
  for f in $SB/.env $SB/volumes/functions/.env; do
    [ -f "$f" ] && v=$(grep -m1 "^$1=" "$f" | cut -d= -f2- | tr -d '"' || true); [ -n "$v" ] && break
  done
  [ -n "$v" ] || v=$(docker exec supabase-edge-functions printenv "$1" 2>/dev/null || true)
  printf '%s' "$v"
}
umask 077
{ echo "JWT_SECRET=$(val JWT_SECRET)"
  SRK="$(val SERVICE_ROLE_KEY)"; [ -n "$SRK" ] || SRK="$(val SUPABASE_SERVICE_ROLE_KEY)"; echo "SERVICE_ROLE_KEY=$SRK"
  echo "SKG_ROOT=$DATA"; } > $E.new
umask 022
chmod 600 $E.new; chown root:root $E.new; mv $E.new $E
grep -q "^JWT_SECRET=.\+" $E && echo "JWT_SECRET: found" || echo "JWT_SECRET: MISSING - nobody will be able to post"
grep -q "^SERVICE_ROLE_KEY=.\+" $E && echo "SERVICE_ROLE_KEY: found (to know who the extra admins are)" || echo "SERVICE_ROLE_KEY: not found (only you are an admin)"

say "service"
cat > /etc/systemd/system/sk-gallery.service <<U
[Unit]
Description=SK Gallery (posted SK Code games)
After=network-online.target
[Service]
User=skgallery
Group=skgallery
EnvironmentFile=$E
ExecStart=/usr/bin/python3 -I $L/gallery.py
Restart=always
RestartSec=5
Nice=5
MemoryMax=400M
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ReadWritePaths=$DATA
[Install]
WantedBy=multi-user.target
U
# the service reads its settings as root (systemd) - the file itself stays root-only
systemctl daemon-reload
systemctl enable sk-gallery >/dev/null 2>&1
systemctl restart sk-gallery
sleep 2
systemctl is-active --quiet sk-gallery && echo "service: running" || { echo "service didn't start:"; journalctl -u sk-gallery -n 20 --no-pager; exit 1; }
echo "health: $(curl -s http://127.0.0.1:8745/sk-gallery/api/health)"

say "Caddy route"
CF=/etc/caddy/Caddyfile
cp $CF $CF.before-sk-gallery
python3 - "$CF" <<'PY'
import sys, re
p = sys.argv[1]; s = open(p).read()
if "sk-gallery-route" in s:
    print("Caddy: gallery route already there"); sys.exit()
m = re.search(r"(?m)^[ \t]*# chausima-search: only the JSON search answer from YaCy\n", s) or \
    re.search(r"(?m)^[^\n#]*hehs-live\.duckdns\.org[^\n]*\{[ \t]*\n", s)
if not m:
    print("Caddy: couldn't find where auth.chausima.com is set up"); sys.exit(1)
add = """\t# sk-gallery-route: posted SK Code games (gallery.py)
\thandle /sk-gallery/* {
\t\theader Access-Control-Allow-Origin "*"
\t\theader Access-Control-Allow-Methods "GET, POST, OPTIONS"
\t\theader Access-Control-Allow-Headers "authorization, content-type"
\t\t@opt method OPTIONS
\t\trespond @opt 204
\t\trequest_body {
\t\t\tmax_size 11MB
\t\t}
\t\treverse_proxy 127.0.0.1:8745
\t}
"""
pos = m.start() if "chausima-search" in m.group(0) else m.end()
s = s[:pos] + add + s[pos:]
open(p, "w").write(s); print("Caddy: gallery route added")
PY
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1 && systemctl reload caddy; then echo "Caddy reloaded"
else cp $CF.before-sk-gallery $CF; systemctl reload caddy; echo "Caddy: didn't validate - put back"; exit 1; fi
sleep 2
echo "from outside: $(curl -s https://auth.chausima.com/sk-gallery/api/health)"
n=$(curl -s -o /dev/null -w '%{http_code}' -X POST "https://auth.chausima.com/sk-gallery/api/post?title=test&by=test"); echo "posting without signing in -> $n (want 401)"
a=$(curl -s -o /dev/null -w '%{http_code}' https://auth.chausima.com/auth/v1/health); echo "sign-in still -> $a"
echo "SK Gallery is installed: https://games.civilinitiatives.org/gallery/"
