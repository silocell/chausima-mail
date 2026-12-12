#!/usr/bin/env bash
# Watch Chausima Mail's requests at the web server, to see why some are turned down.
# Caddy writes one line per request to /var/log/caddy/mail-debug.log. Passwords are never written: Caddy replaces
# the Authorization header with the word REDACTED, so the log only shows WHETHER a password was sent.
#   sudo bash watch-mail.sh on      start writing the log (then use Mail until it signs you out)
#   sudo bash watch-mail.sh show    what happened in the last 15 minutes
#   sudo bash watch-mail.sh off     stop and delete the log
# Never touches the firewall. Puts the old web server settings back if the new ones don't check out.
set -uo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
CF=/etc/caddy/Caddyfile; LOG=/var/log/caddy/mail-debug.log
case "${1:-show}" in
on)
  grep -q "chausima-mail-debuglog" $CF && { echo "already on"; exit 0; }
  mkdir -p /var/log/caddy; chown caddy:caddy /var/log/caddy 2>/dev/null; restorecon -R /var/log/caddy 2>/dev/null
  cp $CF $CF.before-watch
  python3 - "$CF" <<'PY'
import sys; p=sys.argv[1]; s=open(p).read()
i=s.index('mail.chausima.com'); j=s.index('{', i)+1
add='\n\t# chausima-mail-debuglog\n\tlog {\n\t\toutput file /var/log/caddy/mail-debug.log {\n\t\t\troll_size 5MiB\n\t\t\troll_keep 1\n\t\t}\n\t\tformat json\n\t}\n'
open(p,'w').write(s[:j]+add+s[j:])
PY
  if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1 && systemctl reload caddy; then
    echo "on. Now sign in to Mail on the iPad and switch folders until it signs you out, then run:  ... watch-mail.sh show"
  else cp $CF.before-watch $CF; systemctl reload caddy; echo "the web server didn't accept it - put back, nothing changed"; fi ;;
off)
  if grep -q "chausima-mail-debuglog" $CF; then
    cp $CF $CF.before-watch-off
    python3 - "$CF" <<'PY'
import re,sys; p=sys.argv[1]; s=open(p).read()
s=re.sub(r"\n\t# chausima-mail-debuglog\n\tlog \{\n.*?\n\t\}\n", "\n", s, count=1, flags=re.S)
open(p,'w').write(s)
PY
    if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1 && systemctl reload caddy; then echo "off"; else cp $CF.before-watch-off $CF; systemctl reload caddy; echo "couldn't switch it off - left as it was"; fi
  else echo "wasn't on"; fi
  rm -f $LOG ${LOG%.log}-*.log; echo "log deleted" ;;
show)
  [ -s $LOG ] || { echo "nothing logged yet (is it on? run: watch-mail.sh on)"; exit 0; }
  python3 - "$LOG" <<'PY'
import json, sys, time
cut = time.time() - 15*60
rows = []
for line in open(sys.argv[1], errors="replace"):
    try: d = json.loads(line)
    except Exception: continue
    if d.get("ts", 0) < cut: continue
    r = d.get("request", {}); h = r.get("headers", {}) or {}
    uri = r.get("uri", "")
    if not uri.startswith("/jmap"): continue
    ua = (h.get("User-Agent") or [""])[0]
    dev = "iPad/iPhone" if ("iPad" in ua or "iPhone" in ua or ("Macintosh" in ua and "Mobile" in ua)) else ("Mac" if "Macintosh" in ua else ("Windows" if "Windows" in ua else ("Android" if "Android" in ua else ua[:20])))
    auth = h.get("Authorization")
    a = "none" if not auth else ("empty" if auth == [""] else "sent")
    ip = r.get("remote_ip", "")
    ip = ".".join(ip.split(".")[:2]) + ".x.x" if ip.count(".") == 3 else ip.split(":")[0] + ":..."
    rows.append((d["ts"], r.get("method",""), uri[:24], d.get("status"), a, r.get("proto",""), dev, ip, d.get("duration",0)))
if not rows: print("no Mail requests in the last 15 minutes"); sys.exit()
print(f"{'time':8} {'req':16} {'answer':6} {'password':8} {'http':8} {'device':11} from")
for ts, m, u, st, a, pr, dev, ip, du in rows[-40:]:
    mark = "  <-- turned down" if st == 401 else ""
    print(f"{time.strftime('%H:%M:%S', time.localtime(ts))} {m+' '+u:16.16} {st!s:6} {a:8} {pr:8.8} {dev:11.11} {ip}{mark}")
bad = [r for r in rows if r[3] == 401]
print(f"\n{len(rows)} Mail requests, {len(bad)} turned down. Turned down with no password sent: {sum(1 for r in bad if r[4] != 'sent')}")
PY
  ;;
*) echo "use: on | show | off" ;;
esac
