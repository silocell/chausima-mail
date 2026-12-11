#!/usr/bin/env bash
# Puts the December 2026 redesign live on HEH-Live: Mail's page, the sign-in page (auth.chausima.com),
# Chausima Design's front page and Remix page, and net.chausima.com. Only copies page files; ends straight away.
# Never touches the firewall.   bash server/redesign-deploy.sh
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
bash "$HERE/deploy.sh"
sudo install -m 644 "$HERE/auth/site/index.html" /srv/hwl-signin/index.html && echo "sign-in page: updated"
sudo install -m 644 "$HERE/design/site/index.html" /srv/chausima-design/index.html
sudo mkdir -p /srv/chausima-design/remix && sudo install -m 644 "$HERE/design/site/remix/index.html" /srv/chausima-design/remix/index.html && echo "Chausima Design pages: updated"
sudo cp "$HERE/net/index.html" /srv/hwl-net/index.html && echo "net.chausima.com: updated"
sudo chcon -R -t httpd_sys_content_t /srv/hwl-signin /srv/chausima-design/index.html /srv/chausima-design/remix /srv/hwl-net 2>/dev/null || true
echo "REDESIGN IS LIVE (refresh each page once)."
