#!/usr/bin/env bash
# Send: one-time links for passwords and messages, and file transfers, encrypted in the browser.
#   https://send.chausima.com          Chausima Send   - anyone can send
#   https://send.civilinitiatives.org  Launchpad Send  - sending needs a Launchpad account (who and when is recorded)
# Built from 1time.io (MIT, https://github.com/shingrus/1time.io) at a fixed version, with patch.py: transfers up to
# 1 GB kept 1 and a half days; passwords and messages kept for the views and days the sender picks; stops taking files
# before the disk fills. Needs DNS: an A record "send" -> this server on chausima.com and civilinitiatives.org.
#   sudo bash install.sh
# Safe to re-run (keeps everything that's been sent). Never reloads the firewall.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
O=/opt/chz-send; L=/usr/local/lib/chz-send; SB=/home/opc/supabase; CF=/etc/caddy/Caddyfile
UPSTREAM=6ef14ac8f4af5e1bf5f1602f0383e063b9cc4e4e      # 1time.io version this is tested with
CH=${SEND_CHAUSIMA:-send.chausima.com}; LP=${SEND_LAUNCHPAD:-send.civilinitiatives.org}
say() { echo "== $*"; }
docker compose version >/dev/null 2>&1 || { echo "needs Docker with the compose plugin"; exit 1; }

say "source (1time.io $UPSTREAM) and our changes"
mkdir -p $O $L /srv/chz-send/data/files
rm -rf $O/src && mkdir -p $O/src
curl -fsSL https://codeload.github.com/shingrus/1time.io/tar.gz/$UPSTREAM | tar xz -C $O/src --strip-components=1
python3 "$HERE/patch.py" $O/src "$HERE"
install -m 644 "$HERE/compose.yml" $O/compose.yml

say "building and starting (first time: several minutes)"
cd $O && docker compose -f compose.yml build -q && docker compose -f compose.yml up -d --remove-orphans >/dev/null
cd - >/dev/null

say "Launchpad Send's door (sign-in check)"
install -m 644 "$HERE/gate.py" $L/gate.py
id chzsend >/dev/null 2>&1 || useradd -r -M -d /nonexistent -s /sbin/nologin chzsend
mkdir -p /var/log/chz-send && chown chzsend:chzsend /var/log/chz-send && chmod 750 /var/log/chz-send
v=""; for f in $SB/.env $SB/volumes/functions/.env; do [ -f "$f" ] && v=$(grep -m1 '^JWT_SECRET=' "$f" | cut -d= -f2- | tr -d '"' || true); [ -n "$v" ] && break; done
[ -n "$v" ] || v=$(docker exec supabase-edge-functions printenv JWT_SECRET 2>/dev/null || true)
mkdir -p /etc/chz-send && chmod 700 /etc/chz-send
( umask 077; printf 'JWT_SECRET=%s\n' "$v" > /etc/chz-send/env )
[ -n "$v" ] && echo "JWT_SECRET: found" || echo "JWT_SECRET: MISSING - nobody will be able to send on $LP"
cat > /etc/systemd/system/chz-send-gate.service <<'U'
[Unit]
Description=Launchpad Send: sign-in check before sending
After=network-online.target
[Service]
EnvironmentFile=/etc/chz-send/env
ExecStart=/usr/bin/python3 -I /usr/local/lib/chz-send/gate.py
Restart=always
RestartSec=3
User=chzsend
Group=chzsend
Environment=SEND_LOG_DIR=/var/log/chz-send
ProtectSystem=strict
ReadWritePaths=/var/log/chz-send
ProtectHome=yes
PrivateTmp=yes
NoNewPrivileges=yes
[Install]
WantedBy=multi-user.target
U
systemctl daemon-reload; systemctl enable chz-send-gate >/dev/null 2>&1; systemctl restart chz-send-gate

say "Caddy"
cp $CF $CF.before-send
python3 - "$CF" "$CH" "$LP" <<'PY'
import re, sys
cf, ch, lp = sys.argv[1:]
s = open(cf).read()
s = re.sub(r"\n?# chz-send begin\n.*?# chz-send end\n", "\n", s, flags=re.S)
block = """# chz-send begin
%s {
\tencode zstd gzip
\treverse_proxy 127.0.0.1:8724
}
%s {
\tencode zstd gzip
\t@create {
\t\tmethod POST
\t\tpath /api/saveSecret /api/saveFile /api/request
\t}
\tforward_auth @create 127.0.0.1:8723 {
\t\turi /check
\t}
\treverse_proxy 127.0.0.1:8724
}
# chz-send end
""" % (ch, lp)
open(cf, "w").write(s.rstrip("\n") + "\n\n" + block)
print("Caddy: Chausima Send on %s, Launchpad Send on %s" % (ch, lp))
PY
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1; then
  systemctl reload caddy && echo "Caddy reloaded"
else
  cp $CF.before-send $CF; echo "Caddy didn't accept the change: put the old settings back"; caddy validate --config $CF --adapter caddyfile 2>&1 | tail -3; exit 1
fi

say "check"
sleep 3
echo "Send: $(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8724/ || echo down) (want 200)"
if curl -s http://127.0.0.1:8723/health | grep -q ok; then echo "door: up"
else echo "door: DOWN - its log:"; journalctl -u chz-send-gate -n 15 --no-pager | tail -15; fi
echo "sending on $LP without signing in: $(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '{}' https://$LP/api/saveSecret || echo 'not yet') (want 401)"
for h in $CH $LP; do echo "$h: $(curl -s -o /dev/null -w '%{http_code}' https://$h/ || echo 'not yet - check its DNS record')"; done
