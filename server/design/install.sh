#!/usr/bin/env bash
# Chausima Design at https://design.chausima.com
#   Free design apps (ArtCraft's Crafting Apps: MIT or Apache-2.0) that run in the browser, plus
#   desktop downloads. Plain files only: no database, no accounts, nothing runs on the server.
#   The apps are served exactly as released, with their own icons. Chausima Design's own page carries the
#   Chausima Design logo; ArtCraft is credited in plain text.
# Needs DNS at GoDaddy:  A  design  140.238.91.12
# Safe to re-run. Checks for new app versions every night at 05:10. Never touches the firewall.
#   Run:  sudo bash install.sh
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
R=/srv/chausima-design; CF=/etc/caddy/Caddyfile
say() { echo "== $*"; }
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }

say "files"
mkdir -p $R/apps /usr/local/lib/chausima-design
install -m 644 "$HERE/site/index.html" $R/index.html
install -m 755 "$HERE/fetch.py" /usr/local/lib/chausima-design/fetch.py
install -m 644 "$HERE/logo.py" /usr/local/lib/chausima-design/logo.py
mkdir -p /usr/local/lib/chausima-design/logo
install -m 644 "$HERE"/logo/*.png "$HERE"/logo/chausima.svg /usr/local/lib/chausima-design/logo/
install -m 644 "$HERE/logo/chausima.svg" $R/chausima.svg

say "apps (first time: about 100 MB, a minute or two)"
python3 /usr/local/lib/chausima-design/fetch.py $R
chmod -R a+rX $R
if command -v selinuxenabled >/dev/null && selinuxenabled; then chcon -R -t httpd_sys_content_t $R 2>/dev/null || true; fi

say "nightly update check"
cat > /etc/systemd/system/chausima-design-update.service <<'U'
[Unit]
Description=Chausima Design: check for new app versions
After=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/bin/python3 /usr/local/lib/chausima-design/fetch.py /srv/chausima-design
ExecStartPost=/usr/bin/chmod -R a+rX /srv/chausima-design
Nice=10
U
cat > /etc/systemd/system/chausima-design-update.timer <<'U'
[Unit]
Description=Chausima Design nightly update check
[Timer]
OnCalendar=*-*-* 05:10
RandomizedDelaySec=10m
Persistent=true
[Install]
WantedBy=timers.target
U
systemctl daemon-reload
systemctl enable --now chausima-design-update.timer >/dev/null
echo "timer on"

say "Caddy"
cp $CF $CF.before-design
if ! grep -q '^design.chausima.com' $CF; then
  cat >> $CF <<'C'

design.chausima.com {
	root * /srv/chausima-design
	header {
		X-Content-Type-Options nosniff
		Referrer-Policy strict-origin-when-cross-origin
	}
	@fixed path_regexp ^/(index\.html|apps\.json|apps/[a-z]+/(index\.html|app/parts\.txt|app/[a-z]+-web\.js)?)?$
	header @fixed Cache-Control no-cache
	@parts path_regexp ^/apps/[a-z]+/app/[^/]+\.part-[a-z]+$
	header @parts {
		Content-Type application/octet-stream
		Cache-Control "public, max-age=31536000, immutable"
	}
	@wasm path *.wasm
	header @wasm Content-Type application/wasm
	encode zstd gzip
	file_server
}
C
fi
# the Launchpad's address for it just sends people to the Chausima one (keep its DNS record pointing here)
if ! grep -q '^design.civilinitiatives.org' $CF; then
  cat >> $CF <<'C'

design.civilinitiatives.org {
	redir https://design.chausima.com{uri} permanent
}
C
fi
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1 && systemctl reload caddy; then echo "Caddy reloaded"
else cp $CF.before-design $CF; systemctl reload caddy; echo "Caddy: didn't validate - put back"; exit 1; fi

say "check"
sleep 6
echo "home page: $(curl -s -o /dev/null -w '%{http_code}' https://design.chausima.com/ || echo 'not yet (DNS or certificate still coming)')"
echo "design.civilinitiatives.org -> $(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' https://design.civilinitiatives.org/ || echo 'not yet')"
python3 - <<'P'
import json
for a in json.load(open("/srv/chausima-design/apps.json"))["apps"]:
    print(f"  {a['name']:7} browser: {'yes ' + a.get('version','') if a.get('web') else 'no'}   as released, own icon: {'yes' if a.get('as_released') and not a.get('rebranded') else 'NO'}   downloads: {', '.join(a.get('downloads',{})) or 'none'}")
P
echo "Done. Open https://design.chausima.com"
