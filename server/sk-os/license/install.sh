#!/usr/bin/env bash
# Spire OS licence service: https://auth.chausima.com/spire/ (the page) and /spire/api/ (the service).
# Run server/auth/install.sh first. Safe to re-run. Secrets are copied, never printed. Never reloads the firewall.
#   sudo bash install.sh
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
L=/usr/local/lib/spire-license; E=/etc/spire-license; V=/var/lib/spire-license; SB=/home/opc/supabase; CF=/etc/caddy/Caddyfile
say() { echo "== $*"; }
say "service user and folders"
id spirelic >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin spirelic
mkdir -p $L $E $V /srv/hwl-signin/spire
install -m 644 "$HERE/spire_license.py" $L/spire_license.py
install -m 700 "$HERE/spire-license-admin" /usr/local/bin/spire-license-admin
install -m 644 "$HERE/site/index.html" /srv/hwl-signin/spire/index.html
chmod 755 /srv/hwl-signin/spire
if command -v selinuxenabled >/dev/null && selinuxenabled; then chcon -R -t httpd_sys_content_t /srv/hwl-signin 2>/dev/null || true; fi
chown spirelic:spirelic $V; chmod 700 $V
say "secrets (copied or made here, not shown)"
val() { local v=""; for f in $SB/.env $SB/volumes/functions/.env; do [ -f "$f" ] && v=$(grep -m1 "^$1=" "$f" | cut -d= -f2- | tr -d '"' || true); [ -n "$v" ] && break; done; printf '%s' "$v"; }
[ -s $E/mark-secret ] || python3 -c 'import secrets; print(secrets.token_urlsafe(48))' > $E/mark-secret
chmod 600 $E/mark-secret; chown root:root $E/mark-secret
umask 077
{ echo "JWT_SECRET=$(val JWT_SECRET)"; echo "SPIRE_MARK_SECRET=$(cat $E/mark-secret)"; } > $E/env.new
umask 022
chmod 640 $E/env.new; chown root:spirelic $E/env.new; mv $E/env.new $E/env
chmod 755 $E; chmod 640 $E/env
grep -q "^JWT_SECRET=.\+" $E/env && echo "JWT_SECRET: found" || { echo "JWT_SECRET: MISSING - sign-in can't be checked"; exit 1; }
say "extras bundle"
if [ ! -s $V/extras.tar ]; then
  t=$(mktemp -d); mkdir -p $t/share/spire
  printf 'Spire extras\nPut our own apps and tools in /var/lib/spire-license/extras.tar on the server (an ordinary tar).\n' > $t/share/spire/README.txt
  tar cf $V/extras.tar -C $t . && rm -rf $t; echo "made a starter bundle ($V/extras.tar): replace it with the real extras any time"
fi
chown spirelic:spirelic $V/extras.tar; chmod 600 $V/extras.tar
say "the service"
cat > /etc/systemd/system/spire-license.service <<'U'
[Unit]
Description=Spire OS licence service (auth.chausima.com/spire)
After=network-online.target
[Service]
User=spirelic
EnvironmentFile=/etc/spire-license/env
ExecStart=/usr/bin/python3 /usr/local/lib/spire-license/spire_license.py
Restart=always
RestartSec=3
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
ReadWritePaths=/var/lib/spire-license
PrivateTmp=yes
MemoryMax=300M
[Install]
WantedBy=multi-user.target
U
systemctl daemon-reload; systemctl enable -q spire-license; systemctl restart spire-license; sleep 2
curl -fsS http://127.0.0.1:8742/spire/api/health >/dev/null && echo "spire-license: running" || { echo "spire-license: NOT running"; journalctl -u spire-license -n 20 --no-pager; exit 1; }
say "Caddy: /spire on auth.chausima.com"
grep -q "# hwl-signin-route" $CF || { echo "auth.chausima.com isn't set up yet: run server/auth/install.sh first"; exit 1; }
cp $CF $CF.before-spire-license
python3 - "$CF" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
s = re.sub(r"\t# spire-license-route.*?# spire-license-route-end\n", "", s, flags=re.S)
add = ("\t# spire-license-route\n"
       "\t@spirepage {\n\t\thost auth.chausima.com\n\t\tpath /spire /spire/\n\t}\n"
       "\thandle @spirepage {\n\t\troot * /srv/hwl-signin\n\t\trewrite * /spire/index.html\n\t\theader Cache-Control no-cache\n"
       "\t\theader X-Frame-Options DENY\n\t\theader Referrer-Policy no-referrer\n\t\tfile_server\n\t}\n"
       "\t@spireapi {\n\t\thost auth.chausima.com\n\t\tpath /spire/api/*\n\t}\n"
       "\thandle @spireapi {\n\t\trequest_body {\n\t\t\tmax_size 8KB\n\t\t}\n\t\treverse_proxy 127.0.0.1:8742\n\t}\n"
       "\t# spire-license-route-end\n")
i = s.index("\t# hwl-signin-route")
open(p, "w").write(s[:i] + add + s[i:])
PY
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1; then systemctl reload caddy && echo "Caddy reloaded"
else cp $CF.before-spire-license $CF; echo "Caddy didn't accept it - put back"; caddy validate --config $CF --adapter caddyfile 2>&1 | tail -3; exit 1; fi
say "check"; sleep 1
echo "page: $(curl -s -o /dev/null -w '%{http_code} %{content_type}' https://auth.chausima.com/spire/ || echo 'no answer')   (want 200 text/html)"
echo "service: $(curl -s https://auth.chausima.com/spire/api/health || echo 'no answer')   (want {\"ok\": true})"
echo "Done. Make a key at https://auth.chausima.com/spire/   Admin: sudo /usr/local/bin/spire-license-admin list | revoke <email> | trace <mark>"
