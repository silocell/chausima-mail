#!/usr/bin/env bash
# auth.chausima.com: the server's new address, and the HWL Systems sign-in page for every HWL Systems app.
#  - the server answers on auth.chausima.com exactly as on hehs-live.duckdns.org (both keep working; apps move over later)
#  - https://auth.chausima.com/ is the sign-in page: Microsoft, Google, or a Launchpad / Chausima password
#  - sign-ins may return to any civilinitiatives.org or chausima.com address (the sign-in service's list)
#  - "Sign in with Chausima" (Chausima Suite and other Chausima tools) opens this page
# Microsoft and Google still send people back through the old address, so nothing changes in their settings yet.
# Safe to re-run. Never touches the firewall.   sudo bash install.sh
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"; SB=/home/opc/supabase; CF=/etc/caddy/Caddyfile; W=/srv/hwl-signin
say() { echo "== $*"; }

say "sign-in page"
mkdir -p $W && install -m 644 "$HERE/site/index.html" $W/index.html
if command -v selinuxenabled >/dev/null && selinuxenabled; then chcon -R -t httpd_sys_content_t $W 2>/dev/null || true; fi

say "Caddy: auth.chausima.com"
cp $CF $CF.before-auth
python3 - "$CF" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
m = re.search(r"(?m)^(hehs-live\.duckdns\.org[^\n{]*)\{\n", s)
if not m:
    sys.exit("the hehs-live.duckdns.org block wasn't found - nothing changed")
addr = m.group(1).strip()
if "auth.chausima.com" not in addr:
    addr = addr + ", auth.chausima.com"
head = addr + " {\n"
body_start = m.end()
s = s[:m.start()] + head + s[body_start:]
if "# hwl-signin-route" not in s:
    m2 = re.search(r"(?m)^hehs-live\.duckdns\.org[^\n{]*\{\n", s)
    add = ("\t# hwl-signin-route\n\t@hwlsignin {\n\t\thost auth.chausima.com\n\t\tpath / /index.html\n\t}\n"
           "\thandle @hwlsignin {\n\t\troot * /srv/hwl-signin\n\t\theader Cache-Control no-cache\n\t\theader X-Frame-Options DENY\n"
           "\t\theader Referrer-Policy no-referrer\n\t\tfile_server\n\t}\n")
    s = s[:m2.end()] + add + s[m2.end():]
open(p, "w").write(s)
print("Caddy: " + addr)
PY
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1; then systemctl reload caddy && echo "Caddy reloaded"
else cp $CF.before-auth $CF; echo "Caddy didn't accept it - put back"; caddy validate --config $CF --adapter caddyfile 2>&1 | tail -3; exit 1; fi

say "sign-ins may come back to HWL Systems apps"
cp $SB/.env /root/supabase.env.before-auth
python3 - "$SB/.env" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
want = ["https://civilinitiatives.org/**", "https://*.civilinitiatives.org/**", "https://chausima.com/**", "https://*.chausima.com/**"]
m = re.search(r'(?m)^ADDITIONAL_REDIRECT_URLS="?([^"\n]*)"?$', s)
have = [x for x in (m.group(1).split(",") if m else []) if x]
new = have + [w for w in want if w not in have]
line = 'ADDITIONAL_REDIRECT_URLS="%s"' % ",".join(new)
s = s[:m.start()] + line + s[m.end():] if m else s.rstrip("\n") + "\n" + line + "\n"
open(p, "w").write(s)
print("added" if new != have else "already there")
PY
( cd $SB && docker compose up -d --no-deps auth >/dev/null 2>&1 ) && echo "sign-in service restarted"

say "check"
sleep 6
echo "sign-in page: $(curl -s -o /dev/null -w '%{http_code}' https://auth.chausima.com/ || echo 'not yet') (want 200)"
echo "server on the new address: $(curl -s -o /dev/null -w '%{http_code}' https://auth.chausima.com/auth/v1/health -H "apikey: $(sed -n 's/^ANON_KEY=//p' $SB/.env | tr -d '"')" || echo 'not yet') (want 200)"
echo "old address still: $(curl -s -o /dev/null -w '%{http_code}' https://hehs-live.duckdns.org/auth/v1/health -H "apikey: $(sed -n 's/^ANON_KEY=//p' $SB/.env | tr -d '"')") (want 200)"
c=$(curl -s https://auth.chausima.com/chausima-id/.well-known/openid-configuration | grep -o '"issuer":"[^"]*"'); echo "Chausima ID: ${c:-not answering}"
