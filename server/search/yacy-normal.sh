#!/usr/bin/env bash
# HWL Search back to how it ran before the big crawls (rounds 4 and 5):
#   - YaCy on again (and starting with the server)
#   - the round 4 and round 5 crawl jobs stopped (general sites, and the wide "any website" crawl);
#     rounds 1-3 (the learning sites) carry on as before
#   - the gentle schedule: by day low priority and 120 pages a minute, faster at night (yacy-day timer and
#     the sleep schedule's own night mode, as set up by yacy-schedule.sh and sleep.sh)
#   - the extras from the big crawls switched off: the disk guard timer and the add-a-website service
# Pages already crawled stay in the index.            Run:  sudo bash yacy-normal.sh
set -uo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE=$(cd "$(dirname "$0")" && pwd)
PW=$(sed -n 's/^YACY_ADMIN_PASS=//p' /etc/chausima-yacy.env)
y() { curl -s --digest -u "admin:$PW" -G "http://127.0.0.1:8090/$1" "${@:2}"; }

echo "== YaCy on"
docker update --restart=unless-stopped yacy >/dev/null && docker start yacy >/dev/null && echo "started"
for i in $(seq 1 60); do [ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8090/)" = 200 ] && break; sleep 3; done
[ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8090/)" = 200 ] || { echo "YaCy isn't answering yet - run this again in a minute"; exit 1; }

echo "== stop the round 4 and 5 crawl jobs"
# the sites rounds 4 and 5 started from, taken from their own scripts
HOSTS=$(cat "$HERE/yacy-crawl4.sh" "$HERE/yacy-crawl5.sh" | grep -oE 'https://[a-z0-9.-]+' | sed 's#https://##' | sort -u)
# YaCy's quick way: drop each crawl job by the address it started from (doesn't list every job, which is
# very slow with this many), then clear that site's waiting pages from the queue
stopped=0
for h in $HOSTS; do
  re="//$(echo "$h" | sed 's/\./\\./g')/"
  c=$(curl -s -o /dev/null -w '%{http_code}' --max-time 120 --digest -u "admin:$PW" -G http://127.0.0.1:8090/IndexCreateQueues_p.html \
      -d stack=LOCAL -d option=3 --data-urlencode "pattern=$re" -d delete=)
  curl -s -o /dev/null --max-time 120 --digest -u "admin:$PW" -G http://127.0.0.1:8090/IndexCreateQueues_p.html \
      -d stack=LOCAL -d option=1 --data-urlencode "pattern=.*$h.*" -d delete=
  [ "$c" = 200 ] && stopped=$((stopped+1)) && printf . || printf x
done
echo; echo "cleared $stopped of $(echo "$HOSTS" | wc -l) big-crawl sites (x = YaCy didn't answer for that one)"

echo "== gentle schedule"
systemctl disable --now yacy-diskguard.timer hwl-search-grow >/dev/null 2>&1 || true
systemctl enable --now yacy-day.timer >/dev/null 2>&1 || true
if [ "$(date -u +%H)" -ge 6 ] && [ "$(date -u +%H)" -lt 20 ]; then /usr/local/bin/yacy-mode day; else /usr/local/bin/yacy-mode night; fi

echo "== check"
docker ps -a --filter name=yacy --format '{{.Names}}: {{.Status}}'
echo "search answers in: $(curl -s -o /dev/null -w '%{time_total}s' 'https://auth.chausima.com/search/v1?query=volcano')"
[ -x "$HERE/yacy-status.sh" ] && bash "$HERE/yacy-status.sh" 2>/dev/null | tail -6
