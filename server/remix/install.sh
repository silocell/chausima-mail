#!/usr/bin/env bash
# Chausima Design Remix: the full Craft Anything on HEH-Live, for signed-in Launchpad users, using Launchpad AI
# (the Google Cloud gateway). See remix.py for what it does and how it's kept safe.
#   sudo DESIGN_HOST=design.civilinitiatives.org bash install.sh
# Safe to re-run (it updates Craft Anything to the newest release). Keys are copied, never printed.
# Never reloads the firewall.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
O=/opt/chz-remix; L=/usr/local/lib/chz-remix; R=/srv/chz-remix; E=/etc/chz-remix/env; SB=/home/opc/supabase
say() { echo "== $*"; }
[ "$(uname -m)" = aarch64 ] || { echo "this installer is for the ARM (aarch64) server"; exit 1; }
command -v docker >/dev/null || { echo "Docker isn't installed"; exit 1; }

say "folders"
mkdir -p $O $L /etc/chz-remix $R/jobs $R/out $R/uploads
chmod 700 /etc/chz-remix $R/jobs $R/uploads; chmod 755 $R $R/out
install -m 644 "$HERE/remix.py" $L/remix.py
install -m 755 "$HERE/net.sh" $L/net.sh
if command -v selinuxenabled >/dev/null && selinuxenabled; then chcon -R -t httpd_sys_content_t $R/out 2>/dev/null || true; fi

say "keys (copied, not shown)"
val() {
  local v=""
  for f in $SB/.env $SB/volumes/functions/.env; do
    [ -f "$f" ] && v=$(grep -m1 "^$1=" "$f" | cut -d= -f2- | tr -d '"' || true); [ -n "$v" ] && break
  done
  [ -n "$v" ] || v=$(docker exec supabase-edge-functions printenv "$1" 2>/dev/null || true)
  printf '%s' "$v"
}
LLM_URL="$(val LAUNCHPAD_LLM_URL)"
if [ -z "$LLM_URL" ] && [ -f $SB/volumes/functions/hwchat/index.ts ]; then
  LLM_URL="$(grep -m1 -o 'GCP_LLM = [^;]*"https://[^"]*"' $SB/volumes/functions/hwchat/index.ts | grep -o 'https://[^"]*' || true)"
fi
VOLOPT=""
docker info --format '{{.SecurityOptions}}' 2>/dev/null | grep -q selinux && VOLOPT=",Z"
umask 077
{ echo "JWT_SECRET=$(val JWT_SECRET)"; echo "ANON_KEY=$(val ANON_KEY)"; echo "GROQ_API_KEY=$(val GROQ_API_KEY)"
  SRK="$(val SERVICE_ROLE_KEY)"; [ -n "$SRK" ] || SRK="$(val SUPABASE_SERVICE_ROLE_KEY)"; echo "SERVICE_ROLE_KEY=$SRK"
  echo "LAUNCHPAD_LLM_KEY=$(val LAUNCHPAD_LLM_KEY)"; echo "LAUNCHPAD_LLM_URL=${LLM_URL%/}"; echo "REMIX_VOLUME_OPT=$VOLOPT"; } > $E.new
umask 022
chmod 600 $E.new; chown root:root $E.new; mv $E.new $E
for k in JWT_SECRET ANON_KEY LAUNCHPAD_LLM_KEY LAUNCHPAD_LLM_URL; do
  if grep -q "^$k=.\+" $E; then echo "$k: found"; else echo "$k: MISSING - Remix won't work until it's there"; fi
done
grep -q "^SERVICE_ROLE_KEY=.\+" $E && echo "SERVICE_ROLE_KEY: found (to know who's a priority user or admin)" || echo "SERVICE_ROLE_KEY: not found (only you and the testers get unlimited goes)"
grep -q "^GROQ_API_KEY=.\+" $E && echo "GROQ_API_KEY: found (backup safeguard)" || echo "GROQ_API_KEY: not found (the gateway alone does the safeguard)"

say "Craft Anything (newest release for ARM Linux)"
TOK=""; [ -r /etc/chausima-design/github-token ] && TOK="$(tr -d '[:space:]' < /etc/chausima-design/github-token)"
REL="$(python3 - "$TOK" <<'P'
import json, re, sys, urllib.request
h = {"User-Agent": "chausima-remix-installer", "Accept": "application/vnd.github+json"}
if sys.argv[1]: h["Authorization"] = "Bearer " + sys.argv[1]
try:
    rels = json.load(urllib.request.urlopen(urllib.request.Request("https://api.github.com/repos/storytold/craftanything/releases?per_page=10", headers=h), timeout=60))
except Exception as e:
    print("ERR " + str(e)); sys.exit()
for r in rels:
    if r.get("draft") or r.get("prerelease"): continue
    a = next((a for a in r.get("assets", []) if re.search(r"linux-aarch64\.deb$", a["name"])), None)
    if a: print(r["tag_name"], a["browser_download_url"]); break
else: print("ERR no ARM Linux .deb in the recent releases")
P
)"
case "$REL" in ERR*) echo "couldn't find Craft Anything's release: ${REL#ERR }"; exit 1;; esac
TAG="${REL%% *}"; URL="${REL#* }"
mkdir -p $O/build && cp "$HERE"/image/Dockerfile "$HERE"/image/chromium-wrapper $O/build/
if [ "$(cat $O/version 2>/dev/null)" != "$TAG" ] || ! docker image inspect chausima-remix:latest >/dev/null 2>&1; then
  echo "downloading $TAG"
  curl -fsSL -o $O/build/craft-anything.deb "$URL"
  say "building the job workspace (first time: several minutes)"
  docker build -q -t "chausima-remix:$TAG" -t chausima-remix:latest $O/build >/dev/null
  rm -f $O/build/craft-anything.deb
  echo "$TAG" > $O/version
fi
echo "Craft Anything $TAG: $(docker run --rm --network none chausima-remix:latest craft-anything-cli --version 2>/dev/null | head -1 || echo '?')"

say "the wall around jobs"
cat > /etc/systemd/system/chz-remix-net.service <<'U'
[Unit]
Description=Chausima Design Remix: the wall around jobs (network and firewall rules)
After=docker.service network-online.target
Requires=docker.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/lib/chz-remix/net.sh
[Install]
WantedBy=multi-user.target
U
systemctl daemon-reload
systemctl enable chz-remix-net >/dev/null 2>&1
systemctl restart chz-remix-net
$L/net.sh

say "Remix service"
cat > /etc/systemd/system/chz-remix.service <<'U'
[Unit]
Description=Chausima Design Remix (Craft Anything with Launchpad AI)
After=chz-remix-net.service docker.service
Requires=chz-remix-net.service
[Service]
EnvironmentFile=/etc/chz-remix/env
ExecStart=/usr/bin/python3 -I /usr/local/lib/chz-remix/remix.py
Restart=always
RestartSec=5
Nice=10
ProtectHome=read-only
PrivateTmp=yes
[Install]
WantedBy=multi-user.target
U
systemctl daemon-reload
systemctl enable chz-remix >/dev/null 2>&1
systemctl restart chz-remix
sleep 3
echo "remix: $(curl -s http://127.0.0.1:8721/remix/api/health || echo 'not answering - see: sudo journalctl -u chz-remix -n 30')"
n=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8721/remix/api/me); echo "without signing in -> $n (want 401)"

say "checking the wall (a test job's network can't reach this server)"
if docker run --rm --network chz-remix --dns 1.1.1.1 chausima-remix:latest sh -c 'curl -s -m 5 -o /dev/null http://172.31.77.1:8000/ && echo REACHED || echo blocked' 2>/dev/null | grep -q blocked; then
  echo "this server's database gateway from a job: blocked (good)"
else
  echo "WARNING: a job could reach this server - Remix won't start jobs until the wall is up"; fi
if docker run --rm --network chz-remix --dns 1.1.1.1 chausima-remix:latest sh -c 'curl -s -m 5 -o /dev/null http://169.254.169.254/ && echo REACHED || echo blocked' 2>/dev/null | grep -q blocked; then
  echo "the cloud's metadata service from a job: blocked (good)"
else
  echo "WARNING: a job could reach the cloud's metadata service"; fi
if docker run --rm --network chz-remix --dns 1.1.1.1 chausima-remix:latest sh -c 'curl -s -m 10 -o /dev/null -w "%{http_code}" https://example.com/' 2>/dev/null | grep -q 200; then
  echo "the internet from a job: reachable (good, for studying websites)"
else
  echo "note: a job couldn't reach the internet (website studying won't work)"; fi
echo "Remix is installed. Now run the Design installer so the page and its address are set up."
