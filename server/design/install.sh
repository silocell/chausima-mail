#!/usr/bin/env bash
# Chausima Design at https://design.chausima.com
#   Free design apps (ArtCraft's Crafting Apps: MIT or Apache-2.0) that run in the browser, plus
#   desktop downloads. Plain files only: no database, no accounts, nothing runs on the server.
#   Each app keeps its own icon; the ArtCraft name, mark and links inside it become Chausima Design's (brand.py).
#   Licence files stay in each app's folder.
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
mkdir -p $R/remix && install -m 644 "$HERE/site/remix/index.html" $R/remix/index.html
install -m 755 "$HERE/fetch.py" /usr/local/lib/chausima-design/fetch.py
install -m 644 "$HERE/brand.py" /usr/local/lib/chausima-design/brand.py
install -m 755 "$HERE/packs.py" /usr/local/lib/chausima-design/packs.py
rm -f /usr/local/lib/chausima-design/logo.py
mkdir -p /usr/local/lib/chausima-design/logo
install -m 644 "$HERE"/logo/*.png "$HERE"/logo/replace.json "$HERE"/logo/chausima.svg /usr/local/lib/chausima-design/logo/
install -m 644 "$HERE/logo/chausima.svg" $R/chausima.svg

say "apps (first time: up to about 1 GB for all 17, several minutes)"
python3 /usr/local/lib/chausima-design/fetch.py $R
say "packs for the HWL Launcher (one zip per app; only changed apps are packed again)"
python3 /usr/local/lib/chausima-design/packs.py $R || echo "packs: didn't finish (the website still works)"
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
ExecStartPost=-/usr/bin/python3 /usr/local/lib/chausima-design/packs.py /srv/chausima-design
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
# Which address serves it: DESIGN_HOST=design.civilinitiatives.org (for now) or design.chausima.com (default).
# With design.chausima.com, design.civilinitiatives.org keeps serving the same site (Remix needs it). Our blocks sit between
# "# chausima-design begin/end" markers and are rewritten on every run, so switching is just a re-run.
HOST=${DESIGN_HOST:-design.chausima.com}
case "$HOST" in design.chausima.com|design.civilinitiatives.org) ;; *) echo "DESIGN_HOST must be design.chausima.com or design.civilinitiatives.org"; exit 1;; esac
cp $CF $CF.before-design
python3 - "$CF" "$HOST" <<'P'
import re, sys
cf, host = sys.argv[1], sys.argv[2]
s = open(cf).read()
s = re.sub(r"\n?# chausima-design begin.*?# chausima-design end\n?", "\n", s, flags=re.S)
# an older install's unmarked block for either address
for h in ("design.chausima.com", "design.civilinitiatives.org"):
    s = re.sub(r"\n?" + re.escape(h) + r" \{\n(?:\t.*\n|\n)*?\}\n?", "\n", s)
site = """%s {
\troot * /srv/chausima-design
\theader {
\t\tX-Content-Type-Options nosniff
\t\tReferrer-Policy strict-origin-when-cross-origin
\t}
\t# the HWL Launcher reads the app list and the packs list from its own window
\t@launcher path /apps.json /packs/index.json
\theader @launcher Access-Control-Allow-Origin *
\t@packs path /packs/*.zip
\theader @packs Cache-Control "public, max-age=3600"
\t@fixed path_regexp ^/(index\\.html|apps\\.json|apps/[a-z]+/(index\\.html|app/parts\\.txt|app/[a-z]+-web\\.js)?)?$
\theader @fixed Cache-Control no-cache
\t@parts path_regexp ^/apps/[a-z]+/app/[^/]+\\.part-[a-z]+$
\theader @parts {
\t\tContent-Type application/octet-stream
\t\tCache-Control "public, max-age=31536000, immutable"
\t}
\t@wasm path *.wasm
\theader @wasm {
\t\tContent-Type application/wasm
\t\tCache-Control no-cache
\t}
\t@code path_regexp ^/apps/.*\\.(js|html)$
\theader @code Cache-Control no-cache
\t# Remix (the full Craft Anything, server/remix): its API, and what it builds on a sealed-off origin
\t@remixup path /remix/api/upload
\trequest_body @remixup {
\t\tmax_size 52MB
\t}
\thandle /remix/api/* {
\t\treverse_proxy 127.0.0.1:8721
\t}
\thandle_path /remix/out/* {
\t\troot * /srv/chz-remix/out
\t\theader Content-Security-Policy "sandbox allow-scripts allow-forms allow-popups allow-modals allow-pointer-lock allow-downloads"
\t\theader Cache-Control no-cache
\t\theader X-Robots-Tag noindex
\t\tfile_server
\t}
\t@remixpage path /remix/ /remix/index.html
\theader @remixpage Cache-Control no-cache
\t# LMMS in the browser (server/lmms): its sound threads need a cross-origin isolated page
\t@lmms path /lmms /lmms/*
\theader @lmms {
\t\tCross-Origin-Opener-Policy same-origin
\t\tCross-Origin-Embedder-Policy require-corp
\t\tCross-Origin-Resource-Policy same-origin
\t\tCache-Control no-cache
\t}
\tencode zstd gzip
\tfile_server
}
""" % (host + ", design.civilinitiatives.org" if host == "design.chausima.com" else host)
# Both addresses serve the same site (no redirect yet): Remix knows who's signed in from the Launchpad's
# cookie, which only civilinitiatives.org addresses can read, so it stays reachable there.
s = s.rstrip("\n") + "\n\n# chausima-design begin\n" + site + "# chausima-design end\n"
open(cf, "w").write(s)
print("Caddy: Chausima Design on " + host + (" and design.civilinitiatives.org" if host == "design.chausima.com" else ""))
P
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1 && systemctl reload caddy; then echo "Caddy reloaded"
else cp $CF.before-design $CF; systemctl reload caddy; echo "Caddy: didn't validate - put back"; exit 1; fi

say "check"
sleep 6
echo "home page: $(curl -s -o /dev/null -w '%{http_code}' https://$HOST/ || echo 'not yet (DNS or certificate still coming)')"
[ "$HOST" = design.chausima.com ] && echo "design.civilinitiatives.org: $(curl -s -o /dev/null -w '%{http_code}' https://design.civilinitiatives.org/ || echo 'not yet')"
python3 - <<'P'
import json
for a in json.load(open("/srv/chausima-design/apps.json"))["apps"]:
    print(f"  {a['name']:9} browser: {'yes ' + a.get('version','') if a.get('web') else ('BROKEN (' + a['broken'][0] + ')' if a.get('broken') else 'no')}   Chausima name in: {(('yes' if not a.get('leftovers') else 'LEFT: ' + ', '.join(a['leftovers'])) if a.get('brand') else 'NO') if a.get('web') else '-  '}   downloads: {', '.join(a.get('downloads',{})) or 'none'}")
P
echo "Done. Open https://$HOST"
