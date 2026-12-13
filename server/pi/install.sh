#!/usr/bin/env bash
# π for chausima.com/finder: pauses YaCy, and works out π in binary on the server in maintenance time instead:
# 537 million binary digits the first night, then double each night until the server's memory or disk is the limit.
#   sudo bash install.sh            pause YaCy, set up the π job (runs at the next maintenance: 20:05, or 00:05 on late nights)
#   sudo bash install.sh --now      the same, and start working out π straight away (low priority)
#   sudo bash install.sh --resume   turn YaCy back on (π files stay)
# Digits go to /mnt/launchpad-data/pi/public and are served at https://auth.chausima.com/pi/ (bin-000.bin, ... status.json).
# Never reloads the firewall. Nothing secret involved.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
say() { echo "== $*"; }
if [ -d /mnt/launchpad-data ]; then DATA=/mnt/launchpad-data/pi; else DATA=/srv/pi; fi
PUB=$DATA/public; mkdir -p "$PUB" "$DATA/work"

if [ "${1:-}" = --resume ]; then
  say "turning YaCy back on"
  rm -f /etc/hwl-yacy-paused
  docker update --restart=unless-stopped yacy >/dev/null && docker start yacy >/dev/null && echo "   YaCy started"
  systemctl enable --now yacy-day.timer >/dev/null 2>&1 || true
  /usr/local/bin/yacy-mode auto >/dev/null 2>&1 || true
  exit 0
fi

say "pausing YaCy (HWL Search answers from Wikipedia and videos meanwhile)"
touch /etc/hwl-yacy-paused
docker update --restart=no yacy >/dev/null 2>&1 || true      # the 6 am wake skips containers set to "no"
docker stop -t 60 yacy >/dev/null 2>&1 && echo "   YaCy stopped" || echo "   YaCy was already stopped"
systemctl disable --now yacy-day.timer yacy-night.timer >/dev/null 2>&1 || true
if [ -f /usr/local/bin/hwl-sleep ]; then
  # deep sleep stops every container except these: keep the π job running too
  sed -i "s/grep -vxE 'yacy|stalwart'/grep -vxE 'yacy|stalwart|hwl-pi'/" /usr/local/bin/hwl-sleep
  grep -q "yacy|stalwart|hwl-pi" /usr/local/bin/hwl-sleep && echo "   night jobs leave the π job alone"
fi

say "the π job (/usr/local/bin/hwl-pi)"
cat > /usr/local/bin/hwl-pi <<'P'
#!/usr/bin/env bash
# Works out π in binary, a bigger amount each maintenance night: 537 million binary digits first (about 161 million
# ordinary digits), then double each night, until the next size wouldn't fit in the server's memory or disk.
# π's digits never change, so a bigger run only ADDS files; the ones already served stay as they are.
# Runs in a container at the lowest priority. Safe to run again. "hwl-pi now" skips the wait for maintenance time.
if [ -d /mnt/launchpad-data ]; then DATA=/mnt/launchpad-data/pi; else DATA=/srv/pi; fi
PUB=$DATA/public; WORK=$DATA/work; LOG=/var/log/hwl-pi.log; CH=8388608
log() { echo "$(date '+%F %H:%M') $*" | tee -a $LOG; }
st() { echo "$1" > "$PUB/status.json.tmp" && mv "$PUB/status.json.tmp" "$PUB/status.json"; chcon -t httpd_sys_content_t "$PUB/status.json" 2>/dev/null || true; }
docker ps --format '{{.Names}}' | grep -qx hwl-pi && { echo "π job already running"; exit 0; }
if [ "${1:-}" != now ] && /usr/local/bin/hwl-sleep now 2>/dev/null | grep -q 'now: day'; then echo "daytime: waiting for maintenance"; exit 0; fi
HAVE=$(ls "$PUB"/bin-*.bin 2>/dev/null | wc -l); HAVEBITS=$((HAVE * CH * 8))
if [ "$HAVE" -eq 0 ]; then BITS=$((1<<29)); else BITS=$((HAVEBITS * 2)); fi
BYTES=$((BITS / 8))
MEM=$(awk '/MemAvailable/{print $2*1024}' /proc/meminfo); DISK=$(df -B1 --output=avail "$DATA" | tail -1)
# working out π needs about 10 times the result in memory; keep 3 times the result free on disk
if [ $((BYTES * 10)) -gt "$MEM" ] || [ $((BYTES * 3)) -gt "$DISK" ]; then
  log "biggest size this server can do: $HAVEBITS binary digits (next, $BITS, needs $((BYTES*10/1073741824)) GB memory; $((MEM/1073741824)) GB free)"
  st "{\"done\": true, \"bits\": $HAVEBITS, \"chunks\": $HAVE, \"chunk_bytes\": $CH, \"final\": true}"; exit 0
fi
mkdir -p "$WORK"; rm -f "$WORK"/*
log "starting: $BITS binary digits (have $HAVEBITS)"
if [ "$HAVE" -gt 0 ]; then st "{\"done\": true, \"bits\": $HAVEBITS, \"chunks\": $HAVE, \"chunk_bytes\": $CH, \"next\": $BITS}"
else st "{\"done\": false, \"step\": \"working out π\", \"bits\": $BITS}"; fi
docker rm -f hwl-pi >/dev/null 2>&1 || true
if docker run --name hwl-pi --rm --cpu-shares 128 -e BITS=$BITS -e SKIP=$HAVE -e CH=$CH -v "$WORK:/work:z" python:3.12-slim sh -c '
pip install -q --root-user-action=ignore gmpy2 >/dev/null 2>&1 && python3 - <<"PY"
import gmpy2, os, time
N = int(os.environ["BITS"]); SKIP = int(os.environ["SKIP"]); CH = int(os.environ["CH"]); t0 = time.time()
gmpy2.get_context().precision = N + 512
frac = gmpy2.const_pi() - 3
z = gmpy2.mpz(gmpy2.floor(gmpy2.mul_2exp(frac, N))); del frac
b = z.to_bytes(N // 8, "big") if hasattr(z, "to_bytes") else int(z).to_bytes(N // 8, "big"); del z
assert b[:8].hex() == "243f6a8885a308d3", b[:8].hex()          # π = 3.243F6A8885A308D3... in hexadecimal
open("/work/first.bin", "wb").write(b[:CH])                      # to check against the file already served
for n, i in enumerate(range(0, len(b), CH)):
    if n >= SKIP: open(f"/work/bin-{n:03d}.bin", "wb").write(b[i:i + CH])
print("worked out", N, "binary digits in", int(time.time() - t0), "seconds")
PY' >> $LOG 2>&1; then
  if [ "$HAVE" -gt 0 ] && ! cmp -s "$WORK/first.bin" "$PUB/bin-000.bin"; then log "new run doesn't match the old files - not using it"; exit 1; fi
  mv "$WORK"/bin-*.bin "$PUB"/ && chmod 644 "$PUB"/bin-*.bin && chcon -t httpd_sys_content_t "$PUB"/bin-*.bin 2>/dev/null || true
  rm -f "$WORK"/first.bin
  n=$(ls "$PUB"/bin-*.bin | wc -l)
  st "{\"done\": true, \"bits\": $((n * CH * 8)), \"chunks\": $n, \"chunk_bytes\": $CH, \"finished\": $(date +%s)}"
  log "done: $((n * CH * 8)) binary digits in $n files"
else
  [ "$HAVE" -gt 0 ] && st "{\"done\": true, \"bits\": $HAVEBITS, \"chunks\": $HAVE, \"chunk_bytes\": $CH}" || st "{\"done\": false, \"step\": \"failed - will try again next maintenance\"}"
  log "failed (see above)"; exit 1
fi
P
chmod 755 /usr/local/bin/hwl-pi

cat > /etc/systemd/system/hwl-pi.service <<'U'
[Unit]
Description=Work out π for chausima.com/finder (maintenance time)
[Service]
Type=oneshot
ExecStart=/usr/local/bin/hwl-pi
U
cat > /etc/systemd/system/hwl-pi.timer <<'U'
[Unit]
Description=π job at the start of maintenance
[Timer]
OnCalendar=*-*-* 20:05:00 UTC
OnCalendar=*-*-* 00:05:00 UTC
Persistent=false
[Install]
WantedBy=timers.target
U
systemctl daemon-reload && systemctl enable --now hwl-pi.timer >/dev/null && echo "   runs at 20:05 / 00:05 (UTC) until done"

say "Caddy: auth.chausima.com/pi/"
if command -v selinuxenabled >/dev/null && selinuxenabled; then chcon -R -t httpd_sys_content_t "$DATA/public" 2>/dev/null || true; fi
chmod 755 "$DATA" "$PUB"
CF=/etc/caddy/Caddyfile; cp $CF $CF.before-pi
python3 - "$CF" "$PUB" <<'PY'
import re, sys
p, pub = sys.argv[1], sys.argv[2]; s = open(p).read()
s = re.sub(r"\t# pi-route:.*?\n\t}\n", "", s, flags=re.S)
m = re.search(r"(?m)^[ \t]*# sk-os-route", s) or re.search(r"(?m)^[^\n#]*hehs-live\.duckdns\.org[^\n]*\{[ \t]*\n", s)
if not m: sys.exit("couldn't find where auth.chausima.com is set up")
add = ("\t# pi-route: π in binary for chausima.com/finder (made by hwl-pi)\n"
       "\thandle_path /pi/* {\n\t\theader Access-Control-Allow-Origin \"*\"\n"
       "\t\t@status path /status.json\n\t\theader @status Cache-Control \"no-store\"\n"
       "\t\t@bin path *.bin\n\t\theader @bin Cache-Control \"public, max-age=31536000, immutable\"\n"
       "\t\theader @bin Content-Type \"application/octet-stream\"\n"
       f"\t\troot * {pub}\n\t\tfile_server\n\t}}\n")
i = m.start() if "sk-os-route" in m.group(0) else m.end()
s = s[:i] + add + s[i:]
open(p, "w").write(s)
PY
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1; then systemctl reload caddy && echo "   Caddy reloaded"
else cp $CF.before-pi $CF; echo "   Caddy didn't accept it - put back"; exit 1; fi
[ -f "$PUB/status.json" ] || echo '{"done": false, "step": "waiting for maintenance time"}' > "$PUB/status.json"
chcon -t httpd_sys_content_t "$PUB/status.json" 2>/dev/null || true
sleep 1; echo "   https://auth.chausima.com/pi/status.json: $(curl -s https://auth.chausima.com/pi/status.json)"

if [ "${1:-}" = --now ]; then say "starting π now (in the background)"; systemd-run --unit=hwl-pi-now --collect /usr/local/bin/hwl-pi now >/dev/null && echo "   started: follow it with  sudo tail -f /var/log/hwl-pi.log"; fi
echo; echo "Done. YaCy is paused. Check π with:  sudo tail /var/log/hwl-pi.log; curl -s https://auth.chausima.com/pi/status.json"
