#!/usr/bin/env bash
# HWL Reader: reads one web page and answers a question about it, for HWLAI and HWL Search.
#   ScrapeGraphAI (MIT) + the Groq key Launchpad AI already uses. Signed-in people only; pages must pass the
#   HWL Browser's school-safety check (linkcheck); never reads private, internal or our own addresses.
#   Runs as its own locked-down user on 127.0.0.1:8713; Caddy serves https://hehs-live.duckdns.org/hwl-reader/.
# Keys are copied into /etc/hwl-reader/env (readable by root only) and never printed.
# Safe to re-run. Never touches the firewall.   Run:  sudo bash install.sh
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
O=/opt/hwl-reader; E=/etc/hwl-reader/env; SB=/home/opc/supabase; CF=/etc/caddy/Caddyfile
say() { echo "== $*"; }
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }

say "user and files"
id hwlreader >/dev/null 2>&1 || useradd --system --no-create-home --shell /sbin/nologin hwlreader
mkdir -p $O /etc/hwl-reader
install -m 644 "$HERE/reader.py" $O/reader.py

say "ScrapeGraphAI (first time: a few minutes)"
# ScrapeGraphAI 2.x needs Python 3.12+. Oracle Linux 9's own python3 is 3.9, so use Oracle's python3.12 package.
PY=""
for c in python3.13 python3.12; do command -v $c >/dev/null 2>&1 && { PY=$(command -v $c); break; }; done
if [ -z "$PY" ]; then
  echo "installing Python 3.12 from Oracle Linux's own packages"
  dnf install -y -q python3.12 python3.12-pip >/dev/null 2>&1 || dnf install -y -q python3.12 >/dev/null
  PY=$(command -v python3.12) || { echo "Couldn't install Python 3.12 - tell Claude"; exit 1; }
fi
echo "using $($PY --version)"
# a venv made earlier with the old Python is rebuilt
if [ -x $O/venv/bin/python ] && ! $O/venv/bin/python -c 'import sys; sys.exit(0 if sys.version_info >= (3, 12) else 1)'; then
  mv $O/venv $O/venv.old-python && echo "old venv moved aside" && rm -rf $O/venv.old-python
fi
[ -x $O/venv/bin/python ] || $PY -m venv $O/venv
$O/venv/bin/pip install -q --upgrade pip >/dev/null
$O/venv/bin/pip install -q "scrapegraphai==2.3.1" langchain-openai
$O/venv/bin/python -c "import scrapegraphai, langchain_openai; print('ScrapeGraphAI', scrapegraphai.__version__ if hasattr(scrapegraphai,'__version__') else 'ok')"

say "keys (copied, not shown)"
val() {  # $1 = name: from the Supabase settings, else from the running functions service
  local v=""
  for f in $SB/.env $SB/volumes/functions/.env; do
    [ -f "$f" ] && v=$(grep -m1 "^$1=" "$f" | cut -d= -f2- | tr -d '"' || true); [ -n "$v" ] && break
  done
  [ -n "$v" ] || v=$(docker exec supabase-edge-functions printenv "$1" 2>/dev/null || true)
  printf '%s' "$v"
}
umask 077
{ echo "JWT_SECRET=$(val JWT_SECRET)"; echo "ANON_KEY=$(val ANON_KEY)"; echo "GROQ_API_KEY=$(val GROQ_API_KEY)"; echo "SCRAPEGRAPHAI_TELEMETRY_ENABLED=false"; } > $E.new
umask 022
chmod 600 $E.new; chown root:root $E.new; mv $E.new $E
for k in JWT_SECRET ANON_KEY GROQ_API_KEY; do
  if grep -q "^$k=.\+" $E; then echo "$k: found"; else echo "$k: MISSING - the reader won't work until it's there"; fi
done

say "service"
cat > /etc/systemd/system/hwl-reader.service <<'U'
[Unit]
Description=HWL Reader (reads a web page for HWLAI and HWL Search)
After=network-online.target docker.service
[Service]
User=hwlreader
EnvironmentFile=/etc/hwl-reader/env
ExecStart=/opt/hwl-reader/venv/bin/python -I /opt/hwl-reader/reader.py
Restart=always
RestartSec=3
MemoryMax=1500M
CPUQuota=150%
NoNewPrivileges=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectSystem=strict
ProtectHome=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictSUIDSGID=yes
LockPersonality=yes
CapabilityBoundingSet=
Environment=HOME=/tmp
[Install]
WantedBy=multi-user.target
U
systemctl daemon-reload
systemctl enable hwl-reader >/dev/null 2>&1
systemctl restart hwl-reader
sleep 3
echo "reader: $(curl -s http://127.0.0.1:8713/hwl-reader/health || echo 'not answering - see: sudo journalctl -u hwl-reader -n 30')"

say "Caddy"
cp $CF $CF.before-reader
python3 - "$CF" <<'PY'
import sys, re
p = sys.argv[1]; s = open(p).read()
if 'hwl-reader' in s: print("Caddy: reader route already there"); sys.exit()
m = re.search(r'(?m)^[^\n#]*hehs-live\.duckdns\.org[^\n]*\{[ \t]*\n', s)
if not m: print("Caddy: hehs-live block not found"); sys.exit(1)
add = '''\t# hwl-reader: HWL Reader (ScrapeGraphAI) for HWLAI and HWL Search
\thandle /hwl-reader/* {
\t\trequest_body {
\t\t\tmax_size 8KB
\t\t}
\t\treverse_proxy 127.0.0.1:8713
\t}
'''
s = s[:m.end()] + add + s[m.end():]; open(p, 'w').write(s); print("Caddy: reader route added")
PY
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1 && systemctl reload caddy; then echo "Caddy reloaded"
else cp $CF.before-reader $CF; systemctl reload caddy; echo "Caddy: didn't validate - put back"; exit 1; fi
sleep 2

say "check"
h=$(curl -s -o /dev/null -w '%{http_code}' https://hehs-live.duckdns.org/hwl-reader/health); echo "reader from outside -> $h (want 200)"
n=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"url":"https://en.wikipedia.org/wiki/Photosynthesis"}' https://hehs-live.duckdns.org/hwl-reader/read); echo "reading without signing in -> $n (want 401)"
a=$(curl -s -o /dev/null -w '%{http_code}' https://hehs-live.duckdns.org/auth/v1/health); echo "auth still -> $a"
if [ "$h" != 200 ]; then cp $CF.before-reader $CF; systemctl reload caddy; echo "check failed - Caddy put back"; exit 1; fi
echo "Done. Try it: open HWLAI and paste a link with a question, e.g. 'what does this page say about light? https://en.wikipedia.org/wiki/Photosynthesis'"
