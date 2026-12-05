#!/usr/bin/env bash
# Make Chausima Suite load faster, without reinstalling it:
#  - Caddy compresses what the Suite sends (zstd or gzip): CryptPad's editors are tens of megabytes, so this is
#    most of the loading time on a phone or school Wi-Fi;
#  - the Suite gets both processor cores when it needs them (it was capped at 1.5) and a little more memory.
# How smooth it feels while editing (frames per second) happens on the device itself, not the server.
# Safe to re-run. Never touches the firewall.   sudo bash speed.sh
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
CF=/etc/caddy/Caddyfile
cp $CF $CF.before-suite-speed
python3 - "$CF" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
m = re.search(r"(?m)^suite\.chausima\.com, suite-sandbox\.chausima\.com \{\n(.*?)\n\}", s, flags=re.S)
if not m:
    print("Suite's Caddy block not found - nothing changed"); sys.exit()
body = m.group(1)
if "encode" not in body:
    s = s[:m.start(1)] + "\tencode zstd gzip\n" + body + s[m.end(1):]
    open(p, "w").write(s); print("Caddy: Suite now compressed")
else:
    print("Caddy: already compressed")
PY
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1; then systemctl reload caddy && echo "Caddy reloaded"
else cp $CF.before-suite-speed $CF; echo "Caddy didn't accept it - put back"; exit 1; fi
if docker inspect cryptpad >/dev/null 2>&1; then
  docker update --cpus 2 --memory 3g --memory-swap 3g cryptpad >/dev/null && echo "Suite: can use 2 processor cores and 3 GB"
fi
sz() { curl -s -o /dev/null -w '%{size_download}' -H 'Accept-Encoding: zstd, gzip' "$1"; }
u=https://suite.chausima.com/common/sframe-common-outer.js
echo "a big Suite file now downloads as $(( $(sz $u) / 1024 )) KB (it's about $(( $(curl -s -o /dev/null -w '%{size_download}' $u) / 1024 )) KB uncompressed)"
