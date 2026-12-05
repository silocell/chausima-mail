#!/usr/bin/env bash
# HWL Systems API keys: https://auth.chausima.com/apikeys/ (the page) and https://auth.chausima.com/api/ (the API).
# Run server/auth/install.sh first (it puts auth.chausima.com on the server). Safe to re-run.
#   sudo bash install.sh
# Keys are copied, never printed. Never reloads the firewall.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
L=/usr/local/lib/hwl-api; E=/etc/hwl-api; V=/var/lib/hwl-api; SB=/home/opc/supabase; CF=/etc/caddy/Caddyfile
say() { echo "== $*"; }

say "service user and folders"
id hwlapi >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin hwlapi
mkdir -p $L $E $V /srv/hwl-signin/apikeys
install -m 644 "$HERE/apikeys.py" $L/apikeys.py
install -m 644 "$HERE/site/index.html" /srv/hwl-signin/apikeys/index.html
chmod 755 /srv/hwl-signin/apikeys; chmod 644 /srv/hwl-signin/apikeys/index.html
if command -v selinuxenabled >/dev/null && selinuxenabled; then chcon -R -t httpd_sys_content_t /srv/hwl-signin 2>/dev/null || true; fi
chown hwlapi:hwlapi $V; chmod 700 $V
chmod 750 $E; chown root:hwlapi $E

say "keys (copied, not shown)"
val() {
  local v=""
  for f in $SB/.env $SB/volumes/functions/.env; do
    [ -f "$f" ] && v=$(grep -m1 "^$1=" "$f" | cut -d= -f2- | tr -d '"' || true); [ -n "$v" ] && break
  done
  printf '%s' "$v"
}
[ -s $E/admin-secret ] || { python3 -c 'import secrets; print(secrets.token_urlsafe(32))' > $E/admin-secret; }
chmod 600 $E/admin-secret; chown root:root $E/admin-secret
umask 077
{ echo "JWT_SECRET=$(val JWT_SECRET)"; echo "ANON_KEY=$(val ANON_KEY)"; echo "HWLAPI_ADMIN_SECRET=$(cat $E/admin-secret)"
  SRK="$(val SERVICE_ROLE_KEY)"; [ -n "$SRK" ] || SRK="$(val SUPABASE_SERVICE_ROLE_KEY)"; echo "SERVICE_ROLE_KEY=$SRK"; } > $E/env.new
umask 022
chmod 640 $E/env.new; chown root:hwlapi $E/env.new; mv $E/env.new $E/env
grep -q "^SERVICE_ROLE_KEY=.\+" $E/env && echo "SERVICE_ROLE_KEY: found (to know admins and priority users)" || echo "SERVICE_ROLE_KEY: not found (admins and priority get normal key limits)"
for k in JWT_SECRET ANON_KEY; do grep -q "^$k=.\+" $E/env && echo "$k: found" || echo "$k: MISSING - keys can't be used until it's there"; done

say "the service"
cat > /etc/systemd/system/hwl-api.service <<'U'
[Unit]
Description=HWL Systems API keys (auth.chausima.com/api)
After=network-online.target docker.service

[Service]
User=hwlapi
EnvironmentFile=/etc/hwl-api/env
ExecStart=/usr/bin/python3 /usr/local/lib/hwl-api/apikeys.py
Restart=always
RestartSec=3
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
ReadWritePaths=/var/lib/hwl-api
PrivateTmp=yes
MemoryMax=300M

[Install]
WantedBy=multi-user.target
U
systemctl daemon-reload
systemctl enable -q hwl-api
systemctl restart hwl-api
sleep 2
if curl -fsS http://127.0.0.1:8741/api/health >/dev/null; then echo "hwl-api: running"
else echo "hwl-api: NOT running"; journalctl -u hwl-api -n 20 --no-pager; exit 1; fi

say "Caddy: /apikeys and /api on auth.chausima.com"
grep -q "# hwl-signin-route" $CF || { echo "auth.chausima.com isn't set up yet: run server/auth/install.sh first"; exit 1; }
cp $CF $CF.before-apikeys
python3 - "$CF" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
s = re.sub(r"\t# hwl-api-route.*?# hwl-api-route-end\n", "", s, flags=re.S)
add = ("\t# hwl-api-route\n"
       "\t@hwlapikeys {\n\t\thost auth.chausima.com\n\t\tpath /apikeys /apikeys/*\n\t}\n"
       "\thandle @hwlapikeys {\n\t\tredir /apikeys /apikeys/ 308\n\t\troot * /srv/hwl-signin\n\t\theader Cache-Control no-cache\n"
       "\t\theader X-Frame-Options DENY\n\t\theader Referrer-Policy no-referrer\n\t\tfile_server\n\t}\n"
       "\t@hwlapi {\n\t\thost auth.chausima.com\n\t\tpath /api /api/*\n\t}\n"
       "\thandle @hwlapi {\n\t\trequest_body {\n\t\t\tmax_size 1MB\n\t\t}\n\t\treverse_proxy 127.0.0.1:8741\n\t}\n"
       "\t# hwl-api-route-end\n")
i = s.index("\t# hwl-signin-route")
s = s[:i] + add + s[i:]
open(p, "w").write(s)
PY
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1; then systemctl reload caddy && echo "Caddy reloaded"
else cp $CF.before-apikeys $CF; echo "Caddy didn't accept it - put back"; caddy validate --config $CF --adapter caddyfile 2>&1 | tail -3; exit 1; fi

say "HWL Admin: API keys tab"
if [ -f /usr/local/lib/hwl-admin/agent.py ] && [ -f "$HERE/../hwl-admin/agent.py" ]; then
  install -m 700 "$HERE/../hwl-admin/agent.py" /usr/local/lib/hwl-admin/agent.py
  systemctl restart hwl-admin && echo "HWL Admin agent updated"
else
  echo "HWL Admin agent isn't installed here - run server/hwl-admin/install.sh"
fi

say "check"
sleep 2
for u in https://auth.chausima.com/apikeys https://auth.chausima.com/apikeys/ https://auth.chausima.com/api/; do
  echo "$u -> $(curl -s -o /dev/null -w '%{http_code} %{content_type}' "$u" || echo 'no answer')"
done
echo "(want: 308, then 200 text/html, then 200 application/json)"
echo "Done. Keys page: https://auth.chausima.com/apikeys/   Admin codes: HWL Admin > API keys"
