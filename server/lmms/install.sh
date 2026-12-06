#!/usr/bin/env bash
# LMMS in the browser, at https://design.chausima.com/lmms/ (and design.civilinitiatives.org/lmms/)
#   The browser build of LMMS (GPL-2.0-or-later) from github.com/silocell/heh-lmms, branch web-builds, which
#   GitHub Actions builds from branch web. Plain files only; nothing runs on the server.
#   Its sound threads need the page cross-origin isolated: server/design/install.sh's Caddy block sends
#   COOP/COEP headers for /lmms/*, so run that once after updating it.
#   Run:  sudo bash install.sh          (again any time to take the newest build)
set -e
R=/srv/chausima-design/lmms
SRC=https://codeload.github.com/silocell/heh-lmms/tar.gz/refs/heads/web-builds
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
[ -d /srv/chausima-design ] || { echo "Install Chausima Design first (server/design/install.sh)"; exit 1; }

echo "== download (about 50 MB)"
T=$(mktemp -d /srv/chausima-design/.lmms-new.XXXX)
trap 'rm -rf "$T"' EXIT
curl -fsSL --retry 3 "$SRC" | tar xz -C "$T" --strip-components=1
for f in index.html lmms.js lmms.wasm lmms.data lmms.worker.js qtloader.js; do
  [ -s "$T/$f" ] || { echo "The build is missing $f - nothing changed"; exit 1; }
done
rm -rf "$T/.github" "$T/.git"
chmod -R a+rX "$T"

echo "== swap in"
[ -d "$R" ] && mv "$R" "$R.old"
mv "$T" "$R"
trap - EXIT
rm -rf "$R.old"
if command -v selinuxenabled >/dev/null && selinuxenabled; then chcon -R -t httpd_sys_content_t "$R" 2>/dev/null || true; fi

echo "== app list"
python3 /usr/local/lib/chausima-design/fetch.py /srv/chausima-design >/dev/null 2>&1 || true
grep -q '"lmms"' /srv/chausima-design/apps.json && echo "LMMS is on the Design page" || echo "LMMS isn't on the Design page yet: re-run server/design/install.sh"

echo "== check"
H=design.chausima.com
code=$(curl -s -o /dev/null -w '%{http_code}' https://$H/lmms/ || true)
iso=$(curl -sI https://$H/lmms/ | grep -ci '^cross-origin-embedder-policy: require-corp' || true)
echo "page: $code   isolation headers: $([ "$iso" -ge 1 ] && echo yes || echo 'NO - re-run server/design/install.sh')"
echo "Done. Open https://$H/lmms/"
