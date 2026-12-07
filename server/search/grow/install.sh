#!/usr/bin/env bash
# Chausima Search: "add any website" (grow.py) at https://auth.chausima.com/search/v1/add
#   A small service on 127.0.0.1:8742 that queues a crawl of a website someone asks for. Caddy sends
#   /search/v1/add to it. Validates Caddy before reloading and puts the old Caddyfile back if it fails.
#   Run:  sudo bash install.sh
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
D=$(cd "$(dirname "$0")" && pwd)
install -d /usr/local/lib/hwl-search-grow
install -m 0644 "$D/grow.py" /usr/local/lib/hwl-search-grow/grow.py
cat > /etc/systemd/system/hwl-search-grow.service <<EOF
[Unit]
Description=Chausima Search: add any website
After=network-online.target
[Service]
ExecStart=/usr/bin/python3 /usr/local/lib/hwl-search-grow/grow.py
EnvironmentFile=/etc/chausima-yacy.env
DynamicUser=yes
StateDirectory=hwl-search-grow
Restart=always
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now hwl-search-grow >/dev/null 2>&1
systemctl restart hwl-search-grow
sleep 2
systemctl is-active --quiet hwl-search-grow && echo "service: running" || { echo "service didn't start:"; journalctl -u hwl-search-grow -n 15 --no-pager; exit 1; }

CF=/etc/caddy/Caddyfile
cp $CF $CF.before-grow
python3 - "$CF" <<'PY'
import sys, re
p = sys.argv[1]; s = open(p).read()
if "chausima-search-grow" in s:
    print("Caddy: add-a-site route already there"); sys.exit()
m = re.search(r"(?m)^[ \t]*# chausima-search: only the JSON search answer from YaCy\n", s)
if not m:
    print("Caddy: the search route isn't there - run search-route.sh first"); sys.exit(1)
add = """\t# chausima-search-grow: queue a crawl of a website someone asks for (grow.py)
\thandle /search/v1/add {
\t\theader Access-Control-Allow-Origin "*"
\t\theader Access-Control-Allow-Methods "POST, OPTIONS"
\t\theader Access-Control-Allow-Headers "content-type"
\t\t@opt method OPTIONS
\t\trespond @opt 204
\t\t@notpost not method POST
\t\trespond @notpost 405
\t\trequest_body {
\t\t\tmax_size 4KB
\t\t}
\t\treverse_proxy 127.0.0.1:8742
\t}
"""
s = s[:m.start()] + add + s[m.start():]
open(p, "w").write(s); print("Caddy: add-a-site route added")
PY
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1 && systemctl reload caddy; then echo "Caddy reloaded"
else cp $CF.before-grow $CF; systemctl reload caddy; echo "Caddy: didn't validate - put back"; exit 1; fi
sleep 2
r=$(curl -s -X POST https://auth.chausima.com/search/v1/add -H 'content-type: application/json' -d '{"url":"http://10.0.0.1/"}')
echo "check (a private address must be refused): $r"
case "$r" in *"isn't a website address"*|*"can't be reached"*) echo "OK";; *) echo "unexpected answer - have a look";; esac
s=$(curl -s -o /dev/null -w '%{http_code}' "https://auth.chausima.com/search/v1?query=test"); echo "search still -> $s"
