#!/usr/bin/env bash
# Put a new Anthropic API key in place for Launchpad AI, the edge functions and the emergency page.
# You type the key into a hidden prompt; it's never shown, logged or printed.
#   Run:  sudo bash set-anthropic-key.sh   (needs a terminal: ssh -t)
set -e
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
SB=/home/opc/supabase
read -rsp "Paste the new Anthropic key (hidden), then press Enter: " K; echo
[[ "$K" =~ ^sk-ant-[A-Za-z0-9_-]{20,}$ ]] || { echo "That doesn't look like an Anthropic key (sk-ant-...). Nothing changed."; exit 1; }
done=0
for f in $SB/.env $SB/volumes/functions/.env; do
  [ -f "$f" ] || continue
  if grep -q '^ANTHROPIC_API_KEY=' "$f"; then
    cp "$f" "$f.before-key-$(date +%Y%m%d%H%M%S)"; chmod 600 "$f".before-key-*
    K="$K" python3 -c 'import os,re,sys;p=sys.argv[1];s=open(p).read();open(p,"w").write(re.sub(r"(?m)^ANTHROPIC_API_KEY=.*$",lambda m:"ANTHROPIC_API_KEY="+os.environ["K"],s))' "$f"
    echo "updated $f"; done=1
  fi
done
[ $done = 1 ] || { echo "ANTHROPIC_API_KEY=$K" >> $SB/.env; echo "added it to $SB/.env"; }
unset K
( cd $SB && docker compose up -d --force-recreate --no-deps functions >/dev/null 2>&1 || docker restart supabase-edge-functions >/dev/null ) && echo "functions restarted"
systemctl restart hwl-emergency 2>/dev/null && echo "emergency page restarted" || true
sleep 6
n=$(docker exec supabase-edge-functions printenv ANTHROPIC_API_KEY 2>/dev/null | cut -c1-10)
echo "functions now see a key starting: ${n:-NONE} (only the start is shown)"
