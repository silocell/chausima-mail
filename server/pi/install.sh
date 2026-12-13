#!/usr/bin/env bash
# π for chausima.com/finder: pauses YaCy, and works out π in binary on the server in maintenance time instead:
# binary (537 million digits first) and ordinary digits (100 million first), doubling each night until memory/disk is the limit.
#   sudo bash install.sh            pause YaCy, set up the π job (runs at the next maintenance: 20:05, or 00:05 on late nights)
#   sudo bash install.sh --now      the same, and start working out π straight away (low priority)
#   sudo bash install.sh --resume   stop taking turns: YaCy back on for good (π files stay)
# π and YaCy take turns a week each (hwl-sideweek); on Sundays the websites get lower priority so the side job gets more.
# Digits go to /mnt/launchpad-data/pi/public and are served at https://auth.chausima.com/pi/ (bin-000.bin, ... status.json).
# Never reloads the firewall. Nothing secret involved.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
say() { echo "== $*"; }
if [ -d /mnt/launchpad-data ]; then DATA=/mnt/launchpad-data/pi; else DATA=/srv/pi; fi
PUB=$DATA/public; mkdir -p "$PUB" "$DATA/work"

if [ "${1:-}" = --resume ]; then
  say "turning YaCy back on for good (side weeks off; π files stay)"
  systemctl disable --now hwl-sideweek-start.timer hwl-sideweek-end.timer hwl-pi.timer >/dev/null 2>&1 || true
  systemctl disable hwl-sideweek-boot.service >/dev/null 2>&1 || true
  rm -f /etc/hwl-yacy-paused
  docker update --restart=unless-stopped yacy >/dev/null && docker start yacy >/dev/null && echo "   YaCy started"
  systemctl enable --now yacy-day.timer >/dev/null 2>&1 || true
  /usr/local/bin/yacy-mode auto >/dev/null 2>&1 || true
  exit 0
fi

say "side weeks: π and YaCy take turns, a week each; Sundays give them the spare power"
cat > /usr/local/bin/hwl-sideweek <<'SW'
#!/usr/bin/env bash
# Side weeks on HEH-Live. π and YaCy take turns, a week each, Sunday 06:00 to Sunday 06:00 (UTC).
# The first π week started Sunday 13 December 2026.
#   π week:    YaCy is paused; π grows each maintenance night (hwl-pi).
#   YaCy week: YaCy runs as usual (gentle by day, full power at night); π waits.
# Sundays 06:00-20:00: every website container gets lower CPU priority (a little slower, only when the server is busy)
# and the week's side job gets the spare power.
#   hwl-sideweek week | now | sunday-start | sunday-end | status
REF=$(date -d '2026-12-13 06:00 UTC' +%s); LOG=/var/log/hwl-sideweek.log
say() { echo "$(date '+%F %H:%M') $*" | tee -a $LOG; }
week() { local n=$(( ($(date +%s) - REF) / 604800 )); [ $((n % 2)) -eq 0 ] && echo pi || echo yacy; }
sides() { docker ps --format '{{.Names}}' | grep -vxE 'yacy|hwl-pi'; }
yacy_off() {
  touch /etc/hwl-yacy-paused
  docker update --restart=no yacy >/dev/null 2>&1; docker stop -t 60 yacy >/dev/null 2>&1 && say "YaCy paused (π's week)"
  systemctl disable --now yacy-day.timer >/dev/null 2>&1 || true
}
yacy_on() {
  rm -f /etc/hwl-yacy-paused
  docker update --restart=unless-stopped yacy >/dev/null 2>&1; docker start yacy >/dev/null 2>&1 && say "YaCy running (YaCy's week)"
  systemctl enable --now yacy-day.timer >/dev/null 2>&1 || true; /usr/local/bin/yacy-mode auto >/dev/null 2>&1 || true
}
apply() { if [ "$(week)" = pi ]; then yacy_off; else yacy_on; fi; }
sunday_start() {
  apply
  for c in $(sides); do docker update --cpu-shares 512 "$c" >/dev/null 2>&1; done
  touch /run/hwl-sunday; say "Sunday: websites at lower priority; spare power to $(week)"
  if [ "$(week)" = pi ]; then systemd-run --unit=hwl-pi-sunday --collect /usr/local/bin/hwl-pi now >/dev/null 2>&1 || true
  else docker update --cpu-shares 2048 yacy >/dev/null 2>&1; /usr/local/bin/yacy-mode night >/dev/null 2>&1 || true; fi
}
sunday_end() {
  for c in $(sides); do docker update --cpu-shares 1024 "$c" >/dev/null 2>&1; done
  rm -f /run/hwl-sunday; say "Sunday over: websites back to normal priority"
  [ "$(week)" = yacy ] && { docker update --cpu-shares 1024 yacy >/dev/null 2>&1; /usr/local/bin/yacy-mode auto >/dev/null 2>&1 || true; }
}
case "${1:-status}" in
  week) week ;;
  now)  apply; if [ "$(date -u +%u)" = 7 ] && [ "$(date -u +%H)" -ge 6 ] && [ "$(date -u +%H)" -lt 20 ]; then sunday_start; else [ -f /run/hwl-sunday ] && sunday_end; fi ;;
  sunday-start) sunday_start ;;
  sunday-end) sunday_end ;;
  status) echo "this week: $(week)'s week · Sunday mode: $([ -f /run/hwl-sunday ] && echo on || echo off)"; tail -5 $LOG 2>/dev/null ;;
  *) echo "usage: hwl-sideweek week|now|sunday-start|sunday-end|status"; exit 1 ;;
esac
SW
chmod 755 /usr/local/bin/hwl-sideweek
for t in start end; do
  cat > /etc/systemd/system/hwl-sideweek-$t.service <<U
[Unit]
Description=Side weeks: Sunday $t
[Service]
Type=oneshot
ExecStart=/usr/local/bin/hwl-sideweek sunday-$t
U
done
cat > /etc/systemd/system/hwl-sideweek-start.timer <<'U'
[Unit]
Description=Side weeks: Sunday 06:00 UTC (switch week, websites lower priority)
[Timer]
OnCalendar=Sun *-*-* 06:00:00 UTC
[Install]
WantedBy=timers.target
U
cat > /etc/systemd/system/hwl-sideweek-end.timer <<'U'
[Unit]
Description=Side weeks: Sunday 19:58 UTC (websites back to normal before maintenance)
[Timer]
OnCalendar=Sun *-*-* 19:58:00 UTC
[Install]
WantedBy=timers.target
U
cat > /etc/systemd/system/hwl-sideweek-boot.service <<'U'
[Unit]
Description=Side weeks: put things right after a restart
After=docker.service
Wants=docker.service
[Service]
Type=oneshot
ExecStartPre=/bin/sleep 90
ExecStart=/usr/local/bin/hwl-sideweek now
[Install]
WantedBy=multi-user.target
U
systemctl daemon-reload
systemctl enable --now hwl-sideweek-start.timer hwl-sideweek-end.timer >/dev/null && systemctl enable hwl-sideweek-boot.service >/dev/null
echo "   this week is $(/usr/local/bin/hwl-sideweek week)'s week"
if [ -f /usr/local/bin/hwl-sleep ]; then
  # deep sleep stops every container except these: keep the π job running too
  sed -i "s/grep -vxE 'yacy|stalwart'/grep -vxE 'yacy|stalwart|hwl-pi'/" /usr/local/bin/hwl-sleep
  grep -q "yacy|stalwart|hwl-pi" /usr/local/bin/hwl-sleep && echo "   night jobs leave the π job alone"
fi

say "the π job (/usr/local/bin/hwl-pi)"
cat > /usr/local/bin/hwl-pi <<'P'
#!/usr/bin/env bash
# Works out π on the server in maintenance time, a bigger amount each night, for chausima.com/finder:
#   binary  (bin-NNN.bin, 8 MB each):  537 million binary digits first, then double each night   -> status.json
#   decimal (dec-NNN.txt, 10 million digits each): 100 million digits first, then double          -> dec.json
#   letters (let-NNN.txt, π in base 26, A=0..Z=25): 50 million letters first, then double         -> let.json
# until the next size wouldn't fit in the server's memory or disk. π's digits never change, so a bigger run only ADDS
# files; the ones already online stay. Runs in a container at the lowest priority. Safe to run again.
# "hwl-pi now" skips the wait for maintenance time.
if [ -d /mnt/launchpad-data ]; then DATA=/mnt/launchpad-data/pi; else DATA=/srv/pi; fi
PUB=$DATA/public; WORK=$DATA/work; LOG=/var/log/hwl-pi.log; CH=8388608; DCH=10000000
log() { echo "$(date '+%F %H:%M') $*" | tee -a $LOG; }
put() { echo "$2" > "$PUB/$1.tmp" && mv "$PUB/$1.tmp" "$PUB/$1"; chcon -t httpd_sys_content_t "$PUB/$1" 2>/dev/null || true; }
docker ps --format '{{.Names}}' | grep -qx hwl-pi && { echo "π job already running"; exit 0; }
if [ -x /usr/local/bin/hwl-sideweek ] && [ "$(/usr/local/bin/hwl-sideweek week)" != pi ]; then echo "YaCy's week: π waits until next week"; exit 0; fi
SHARES=128; [ -f /run/hwl-sunday ] && SHARES=2048          # Sundays: π gets the spare power
if [ "${1:-}" != now ] && /usr/local/bin/hwl-sleep now 2>/dev/null | grep -q 'now: day'; then echo "daytime: waiting for maintenance"; exit 0; fi
fits() {   # fits BYTES_OF_RESULT MEMORY_FACTOR
  local mem disk; mem=$(awk '/MemAvailable/{print $2*1024}' /proc/meminfo); disk=$(df -B1 --output=avail "$DATA" | tail -1)
  [ $(($1 * $2)) -le "$mem" ] && [ $(($1 * 3)) -le "$disk" ]
}
run() {    # run MODE SIZE SKIP : the container does the maths, writes new files to $WORK
  mkdir -p "$WORK"; rm -f "$WORK"/*; docker rm -f hwl-pi >/dev/null 2>&1 || true
  docker run --name hwl-pi --rm --cpu-shares $SHARES -e MODE="$1" -e SIZE="$2" -e SKIP="$3" -e CH=$CH -e DCH=$DCH \
    -v "$WORK:/work:z" python:3.12-slim sh -c '
pip install -q --root-user-action=ignore gmpy2 >/dev/null 2>&1 && python3 - <<"PY"
import gmpy2, os, time
MODE = os.environ["MODE"]; N = int(os.environ["SIZE"]); SKIP = int(os.environ["SKIP"]); t0 = time.time()
if MODE == "bin":
    CH = int(os.environ["CH"])
    gmpy2.get_context().precision = N + 512
    frac = gmpy2.const_pi() - 3
    z = gmpy2.mpz(gmpy2.floor(gmpy2.mul_2exp(frac, N))); del frac
    b = z.to_bytes(N // 8, "big") if hasattr(z, "to_bytes") else int(z).to_bytes(N // 8, "big"); del z
    assert b[:8].hex() == "243f6a8885a308d3", b[:8].hex()          # π = 3.243F6A8885A308D3... in hexadecimal
    open("/work/first", "wb").write(b[:CH])
    for n, i in enumerate(range(0, len(b), CH)):
        if n >= SKIP: open(f"/work/bin-{n:03d}.bin", "wb").write(b[i:i + CH])
elif MODE == "let":
    CH = int(os.environ["DCH"])
    gmpy2.get_context().precision = int(N * 4.700439718141092) + 256
    frac = gmpy2.const_pi() - 3
    z = gmpy2.mpz(gmpy2.floor(frac * gmpy2.mpz(26) ** N)); del frac
    d = z.digits(26).rjust(N, "0").translate(str.maketrans("0123456789abcdefghijklmnop", "ABCDEFGHIJKLMNOPQRSTUVWXYZ")).encode(); del z
    assert d[:20] == b"DRSQLOLYRTRODNLHNQTG", d[:20]                # π in base 26, A=0 ... Z=25
    open("/work/first", "wb").write(d[:CH])
    for n, i in enumerate(range(0, len(d), CH)):
        if n >= SKIP: open(f"/work/let-{n:03d}.txt", "wb").write(d[i:i + CH])
else:
    CH = int(os.environ["DCH"])
    gmpy2.get_context().precision = int(N * 3.3219280948873626) + 256
    m = gmpy2.const_pi().digits(10, N + 20)[0]                       # "31415926535..."
    d = m[1:N + 1].encode(); del m                                    # the digits after "3."
    assert d[:20] == b"14159265358979323846", d[:20]
    open("/work/first", "wb").write(d[:CH])
    for n, i in enumerate(range(0, len(d), CH)):
        if n >= SKIP: open(f"/work/dec-{n:03d}.txt", "wb").write(d[i:i + CH])
print(MODE, N, "done in", int(time.time() - t0), "seconds")
PY' >> $LOG 2>&1
}
step() {   # step MODE PREFIX EXT PER_FILE FIRST_SIZE MEMORY_FACTOR STATUS_FILE UNIT
  local mode=$1 pre=$2 ext=$3 per=$4 first=$5 fac=$6 sf=$7 unit=$8 have size bytes n
  have=$(ls "$PUB"/$pre-*.$ext 2>/dev/null | wc -l)
  if [ "$have" -eq 0 ]; then size=$first; else size=$((have * per * 2)); fi
  if [ "$mode" = bin ]; then bytes=$((size / 8)); else bytes=$size; fi
  if ! fits $bytes $fac; then
    log "$mode: biggest size this server can do is $((have * per)) $unit"
    put $sf "{\"done\": $([ "$have" -gt 0 ] && echo true || echo false), \"$unit\": $((have * per)), \"chunks\": $have, \"per\": $per, \"final\": true}"
    return 0
  fi
  log "$mode: starting $size $unit (have $((have * per)))"
  [ "$have" -gt 0 ] && put $sf "{\"done\": true, \"$unit\": $((have * per)), \"chunks\": $have, \"per\": $per, \"next\": $size}" \
                    || put $sf "{\"done\": false, \"step\": \"working out π\", \"next\": $size}"
  if run $mode $size $have; then
    if [ "$have" -gt 0 ] && ! cmp -s -n 1000000 "$WORK/first" "$PUB/$pre-000.$ext"; then log "$mode: new run doesn't match the old files - not using it"; return 1; fi
    mv "$WORK"/$pre-*.$ext "$PUB"/ && chmod 644 "$PUB"/$pre-*.$ext && chcon -t httpd_sys_content_t "$PUB"/$pre-*.$ext 2>/dev/null || true
    rm -f "$WORK"/first; n=$(ls "$PUB"/$pre-*.$ext | wc -l)
    put $sf "{\"done\": true, \"$unit\": $((n * per)), \"chunks\": $n, \"per\": $per, \"finished\": $(date +%s)}"
    log "$mode: done, $((n * per)) $unit in $n files"
  else
    put $sf "{\"done\": $([ "$have" -gt 0 ] && echo true || echo false), \"$unit\": $((have * per)), \"chunks\": $have, \"per\": $per}"
    log "$mode: failed (see above) - will try again next maintenance"; return 1
  fi
}
step bin bin bin $((CH * 8)) $((1 << 29)) 10 status.json bits
step dec dec txt $DCH 100000000 12 dec.json digits
step let let txt $DCH 50000000 14 let.json letters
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

say "π search service (the server searches its own digits, so phones don't download them)"
HERE="$(cd "$(dirname "$0")" && pwd)"
install -m 755 "$HERE/search.py" /usr/local/lib/hwl-pi-search.py
PORT=""; for p in $(seq 8097 8120); do ss -ltn "sport = :$p" | grep -q LISTEN || { PORT=$p; break; }; done
if systemctl is-active --quiet hwl-pi-search && [ -f /etc/hwl-pi-search.port ]; then PORT=$(cat /etc/hwl-pi-search.port); fi
echo "$PORT" > /etc/hwl-pi-search.port
cat > /etc/systemd/system/hwl-pi-search.service <<U
[Unit]
Description=π search for chausima.com/finder (127.0.0.1:$PORT, read-only)
After=network.target
[Service]
ExecStart=/usr/bin/python3 /usr/local/lib/hwl-pi-search.py $PUB $PORT
DynamicUser=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
NoNewPrivileges=yes
ReadOnlyPaths=$PUB
MemoryMax=1G
Nice=10
Restart=always
[Install]
WantedBy=multi-user.target
U
systemctl daemon-reload && systemctl enable hwl-pi-search >/dev/null 2>&1 && systemctl restart hwl-pi-search
sleep 1; systemctl is-active --quiet hwl-pi-search && echo "   running on 127.0.0.1:$PORT" || { echo "   didn't start:"; journalctl -u hwl-pi-search -n 5 --no-pager; }

say "Caddy: auth.chausima.com/pi/"
if command -v selinuxenabled >/dev/null && selinuxenabled; then chcon -R -t httpd_sys_content_t "$DATA/public" 2>/dev/null || true; fi
chmod 755 "$DATA" "$PUB"
CF=/etc/caddy/Caddyfile; cp $CF $CF.before-pi
python3 - "$CF" "$PUB" "$PORT" <<'PY'
import re, sys
p, pub, port = sys.argv[1], sys.argv[2], sys.argv[3]; s = open(p).read()
s = re.sub(r"\t# pi-route:.*?\n\t}\n", "", s, flags=re.S)
m = re.search(r"(?m)^[ \t]*# sk-os-route", s) or re.search(r"(?m)^[^\n#]*hehs-live\.duckdns\.org[^\n]*\{[ \t]*\n", s)
if not m: sys.exit("couldn't find where auth.chausima.com is set up")
add = ("\t# pi-route: π in binary for chausima.com/finder (made by hwl-pi)\n"
       "\thandle_path /pi/* {\n\t\theader Access-Control-Allow-Origin \"*\"\n"
       f"\t\t@search path /search\n\t\treverse_proxy @search 127.0.0.1:{port}\n"
       "\t\t@status path /status.json /dec.json /let.json\n\t\theader @status Cache-Control \"no-store\"\n"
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
[ -f "$PUB/let.json" ] || echo '{"done": false, "step": "waiting for maintenance time"}' > "$PUB/let.json"
[ -f "$PUB/dec.json" ] || echo '{"done": false, "step": "waiting for maintenance time"}' > "$PUB/dec.json"
chcon -t httpd_sys_content_t "$PUB/status.json" "$PUB/dec.json" "$PUB/let.json" 2>/dev/null || true
sleep 1; echo "   https://auth.chausima.com/pi/status.json: $(curl -s https://auth.chausima.com/pi/status.json)"
echo "   search through Caddy: $(curl -s 'https://auth.chausima.com/pi/search?kind=dec&q=1234' | head -c 120)"

/usr/local/bin/hwl-sideweek now >/dev/null 2>&1 || true
if [ "${1:-}" = --now ]; then say "starting π now (in the background)"; systemd-run --unit=hwl-pi-now --collect /usr/local/bin/hwl-pi now >/dev/null && echo "   started: follow it with  sudo tail -f /var/log/hwl-pi.log"; fi
echo; echo "Done. This week: $(/usr/local/bin/hwl-sideweek week)'s week. Check π with:  sudo tail /var/log/hwl-pi.log; curl -s https://auth.chausima.com/pi/status.json"
