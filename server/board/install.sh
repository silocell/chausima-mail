#!/usr/bin/env bash
# Board: a shared whiteboard you can draw on together, live (Excalidraw, MIT).
#   https://board.chausima.com          Chausima Board  - anyone
#   https://whiteboard.civilinitiatives.org  Launchpad Board - drawing is open; joining a live session needs a Launchpad sign-in
# Live sessions are end-to-end encrypted (the key is in the link); the server only passes updates along.
# Nothing goes to Excalidraw's own servers (see patch.py). Needs DNS: an A record "board" -> this server on both
# domains. Uses Launchpad Send's door for the sign-in check, so install Send first.
#   sudo bash install.sh
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
O=/opt/chz-board; CF=/etc/caddy/Caddyfile
EXCALIDRAW=597a2c8fcbfba4f99d3a4d3b0758c663eb18657c     # versions this is tested with
ROOM=03ff435860b508d7cd9e005cfc90f7977ae2a593
CH=${BOARD_CHAUSIMA:-board.chausima.com}; LP=${BOARD_LAUNCHPAD:-whiteboard.civilinitiatives.org}
say() { echo "== $*"; }
docker compose version >/dev/null 2>&1 || { echo "needs Docker with the compose plugin"; exit 1; }
systemctl is-active --quiet chz-send-gate || echo "note: Launchpad Send's door isn't running - install Send first, or live sessions on $LP won't connect"

say "source and our changes"
mkdir -p $O && rm -rf $O/src $O/room-src && mkdir -p $O/src $O/room-src
curl -fsSL https://codeload.github.com/excalidraw/excalidraw/tar.gz/$EXCALIDRAW | tar xz -C $O/src --strip-components=1
curl -fsSL https://codeload.github.com/excalidraw/excalidraw-room/tar.gz/$ROOM | tar xz -C $O/room-src --strip-components=1
python3 "$HERE/patch.py" $O/src
install -m 644 "$HERE/room/Dockerfile" $O/room-src/Dockerfile.chz
install -m 644 "$HERE/compose.yml" $O/compose.yml
sed -i "s#https://board.chausima.com#https://$CH#" $O/compose.yml

say "building and starting (first time: 10-20 minutes, the drawing app is big)"
cd $O && docker compose -f compose.yml build -q && docker compose -f compose.yml up -d --remove-orphans >/dev/null
cd - >/dev/null

say "Caddy"
cp $CF $CF.before-board
python3 - "$CF" "$CH" "$LP" <<'PY'
import re, sys
cf, ch, lp = sys.argv[1:]
s = open(cf).read()
s = re.sub(r"\n?# chz-board begin\n.*?# chz-board end\n", "\n", s, flags=re.S)
block = """# chz-board begin
%s {
\tencode zstd gzip
\treverse_proxy /socket.io/* 127.0.0.1:8731
\treverse_proxy 127.0.0.1:8733
}
%s {
\tencode zstd gzip
\t@live path /socket.io/*
\tforward_auth @live 127.0.0.1:8723 {
\t\turi /signed-in
\t}
\treverse_proxy @live 127.0.0.1:8731
\treverse_proxy 127.0.0.1:8733
}
# chz-board end
""" % (ch, lp)
open(cf, "w").write(s.rstrip("\n") + "\n\n" + block)
print("Caddy: Chausima Board on %s, Launchpad Board on %s" % (ch, lp))
PY
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1; then
  systemctl reload caddy && echo "Caddy reloaded"
else
  cp $CF.before-board $CF; echo "Caddy didn't accept the change: put the old settings back"; caddy validate --config $CF --adapter caddyfile 2>&1 | tail -3; exit 1
fi

say "check"
sleep 3
echo "Board: $(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8733/ || echo down) (want 200)"
echo "live sessions: $(curl -s 'http://127.0.0.1:8731/socket.io/?EIO=4&transport=polling' | head -c 40 | grep -q sid && echo up || echo down)"
echo "live session on $LP without signing in: $(curl -s -o /dev/null -w '%{http_code}' "https://$LP/socket.io/?EIO=4&transport=polling" || echo 'not yet') (want 401)"
for h in $CH $LP; do echo "$h: $(curl -s -o /dev/null -w '%{http_code}' https://$h/ || echo 'not yet - check its DNS record')"; done
