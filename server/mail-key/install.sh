#!/usr/bin/env bash
# Chausima Mail signs in through auth.chausima.com. Safe to re-run.
#   sudo bash install.sh
# auth.chausima.com/mail-api/ passes one kind of request (POST) to the mail server, so the sign-in page can check
# the mail password and make a key (an app password) just for Mail on that device. The password never goes to Mail.
# Nothing secret is printed or stored here. Never reloads the firewall.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE="$(cd "$(dirname "$0")/.." && pwd)"; CF=/etc/caddy/Caddyfile
say() { echo "== $*"; }

grep -q "# hwl-signin-route" $CF || { echo "auth.chausima.com isn't set up yet: run server/auth/install.sh first"; exit 1; }

say "the new sign-in page"
install -m 644 "$HERE/auth/site/index.html" /srv/hwl-signin/index.html
if command -v selinuxenabled >/dev/null && selinuxenabled; then chcon -t httpd_sys_content_t /srv/hwl-signin/index.html 2>/dev/null || true; fi

say "Caddy: auth.chausima.com/mail-api/ -> the mail server"
cp $CF $CF.before-mail-key
python3 - "$CF" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
s = re.sub(r"\t# mail-key-route\n.*?\t# mail-key-route-end\n", "", s, flags=re.S)
# where Mail's own site sends /jmap
m = re.search(r"(?m)^[^#\n]*\bmail\.chausima\.com\b[^{\n]*\{(.*?)\n\}", s, re.S)
up = re.search(r"reverse_proxy\s+(\S+)", m.group(1)) if m else None
if not up: sys.exit("couldn't find the mail server in the Caddyfile")
up = up.group(1); print("mail server:", up)
add = ("\t# mail-key-route\n"
       "\t@mailkey {\n\t\thost auth.chausima.com\n\t\tpath /mail-api /mail-api/\n\t\tmethod POST\n\t}\n"
       "\thandle @mailkey {\n\t\trequest_body {\n\t\t\tmax_size 64KB\n\t\t}\n\t\theader -WWW-Authenticate\n\t\theader Cache-Control no-store\n"
       "\t\trewrite * /jmap/\n\t\treverse_proxy " + up + " {\n\t\t\theader_up Host mail.chausima.com\n\t\t}\n\t}\n"
       "\t# mail-key-route-end\n")
i = s.index("\t# hwl-signin-route")
s = s[:i] + add + s[i:]
open(p, "w").write(s)
PY
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1; then systemctl reload caddy && echo "Caddy reloaded"
else cp $CF.before-mail-key $CF; echo "Caddy didn't accept it - put back"; caddy validate --config $CF --adapter caddyfile 2>&1 | tail -3; exit 1; fi
sleep 1

say "checks"
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' --data '{"using":["urn:ietf:params:jmap:core"],"methodCalls":[]}' https://auth.chausima.com/mail-api/)
echo "mail-api without a password: $code (401 is right)"
code=$(curl -s -o /dev/null -w '%{http_code}' https://auth.chausima.com/mail-api/)
echo "mail-api opened in a browser: $code (anything but 200 is right)"
echo "sign-in page knows Mail: $(curl -s https://auth.chausima.com/ | grep -c 'Chausima Mail')"

say "Mail's page"
bash "$HERE/deploy.sh"
echo
echo "Done. Close Safari fully, open mail.chausima.com and tap 'Sign in with your Chausima Account'."
