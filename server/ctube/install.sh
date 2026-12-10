#!/usr/bin/env bash
# CTube search on HEH-Live: lets chausima.com/ctube search all of YouTube (official YouTube Data API v3).
#   sudo bash install.sh     set up / update (ends straight away)
#   sudo /usr/local/sbin/ctube-key   type the YouTube API key (hidden; run with ssh -t)
# - the service runs as its own user on 127.0.0.1:8746; the key is kept root-only in /etc/ctube/env
# - Caddy sends https://auth.chausima.com/ctube-api/... to it (validated before reload; put back if it fails)
# Safe to re-run. Never reloads the firewall.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
L=/usr/local/lib/ctube; E=/etc/ctube/env
say() { echo "== $*"; }

say "files"
id ctube >/dev/null 2>&1 || useradd --system --no-create-home --shell /sbin/nologin ctube
mkdir -p $L /etc/ctube
install -m 644 "$HERE/ctube.py" $L/ctube.py
[ -f $E ] || { umask 077; echo "YT_KEY=" > $E; umask 022; }
chmod 600 $E; chown root:root $E

say "the key command (sudo ctube-key)"
cat > /usr/local/sbin/ctube-key <<'K'
#!/usr/bin/env bash
# Asks for the YouTube Data API key without showing it, saves it root-only, restarts CTube search.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
E=/etc/ctube/env
read -rsp "Paste the YouTube API key (it won't show), then press Enter: " k; echo
k="$(printf '%s' "$k" | tr -d '[:space:]')"
[[ "$k" =~ ^[A-Za-z0-9_-]{30,60}$ ]] || { echo "That doesn't look like an API key (nothing saved)."; exit 1; }
umask 077
grep -v '^YT_KEY=' $E > $E.new 2>/dev/null || true
echo "YT_KEY=$k" >> $E.new; unset k
chmod 600 $E.new; mv $E.new $E
systemctl restart ctube; sleep 2
h=$(curl -s http://127.0.0.1:8746/ctube-api/health); echo "CTube search: $h"
r=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:8746/ctube-api/popular")
[ "$r" = 200 ] && echo "YouTube answered: the key works. Search is on at chausima.com/ctube" || echo "YouTube didn't accept it ($r): check the key is for 'YouTube Data API v3' (journalctl -u ctube -n 5)"
K
chmod 700 /usr/local/sbin/ctube-key

say "service"
cat > /etc/systemd/system/ctube.service <<U
[Unit]
Description=CTube search (YouTube Data API, for chausima.com/ctube)
After=network-online.target
[Service]
User=ctube
Group=ctube
EnvironmentFile=$E
ExecStart=/usr/bin/python3 -I $L/ctube.py
Restart=always
RestartSec=5
Nice=5
MemoryMax=200M
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
[Install]
WantedBy=multi-user.target
U
systemctl daemon-reload
systemctl enable ctube >/dev/null 2>&1
systemctl restart ctube
sleep 2
systemctl is-active --quiet ctube && echo "service: running" || { echo "service didn't start:"; journalctl -u ctube -n 20 --no-pager; exit 1; }

say "Caddy route"
CF=/etc/caddy/Caddyfile
cp $CF $CF.before-ctube
python3 - "$CF" <<'PY'
import sys, re
p = sys.argv[1]; s = open(p).read()
# an older CTube route is replaced (re-running the installer updates it)
s = re.sub(r"\t# ctube-route:.*?\n\t}\n", "", s, flags=re.S)
m = re.search(r"(?m)^[ \t]*# sk-gallery-route", s) or re.search(r"(?m)^[ \t]*# chausima-search: only the JSON search answer from YaCy\n", s) or \
    re.search(r"(?m)^[^\n#]*hehs-live\.duckdns\.org[^\n]*\{[ \t]*\n", s)
if not m:
    print("Caddy: couldn't find where auth.chausima.com is set up"); sys.exit(1)
add = """\t# ctube-route: CTube search (ctube.py)
\thandle /ctube-api/* {
\t\theader Access-Control-Allow-Origin "*"
\t\t@opt method OPTIONS
\t\trespond @opt 204
\t\treverse_proxy 127.0.0.1:8746
\t}
"""
pos = m.start() if "#" in m.group(0)[:30] else m.end()
s = s[:pos] + add + s[pos:]
open(p, "w").write(s); print("Caddy: CTube route added")
PY
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1 && systemctl reload caddy; then echo "Caddy reloaded"
else cp $CF.before-ctube $CF; systemctl reload caddy; echo "Caddy: didn't validate - put back"; exit 1; fi
sleep 2
echo "from outside: $(curl -s https://auth.chausima.com/ctube-api/health)"
if grep -q '^YT_KEY=.\+' $E; then echo "CTube search is on: chausima.com/ctube"
else echo; echo "CTube search is installed but needs a YouTube API key: run  sudo /usr/local/sbin/ctube-key  (with ssh -t)"; fi
