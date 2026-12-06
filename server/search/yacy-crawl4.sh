#!/usr/bin/env bash
# Chausima Search, round 4: a bigger, all-ages index. Rounds 1-3 crawled learning sites for a school search;
# Chausima Search is now for everyone (the safe search moves to chausima.com/s-web), and most visitors come
# from Bihar and Gujarat, so this adds general reference, news, government and everyday sites in English,
# Hindi and Gujarati. Still our own private index (no peer-to-peer), robots.txt and noindex obeyed, polite
# per site, no logins or search pages. About 1.3 million pages at up to 900 a minute: a day or two.
# Stops itself before the data disk gets full.   Run:  sudo bash yacy-crawl4.sh
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
FREE=$(df -BG --output=avail /mnt/launchpad-data | tail -1 | tr -dc 0-9)
[ "${FREE:-0}" -ge 25 ] || { echo "Only ${FREE} GB free on the data disk - need 25 GB for this crawl. Nothing started."; exit 1; }
PW=$(sed -n 's/^YACY_ADMIN_PASS=//p' /etc/chausima-yacy.env)
code(){ curl -s -o /dev/null -w '%{http_code}' --digest -u "admin:$PW" -G "http://127.0.0.1:8090/$1" "${@:2}"; }
echo "speed: $(code Crawler_p.html -d crawlingPerformance=custom -d customPPM=900)"
crawl(){ echo "$(code Crawler_p.html -d crawlingstart=1 -d crawlingMode=url --data-urlencode "crawlingURL=$1" -d "range=$2" \
  -d crawlingDepth=8 -d crawlingDomMaxCheck=on -d "crawlingDomMaxPages=$3" -d crawlingQ=off -d indexText=on -d indexMedia=off \
  -d storeHTCache=off -d obeyHtmlRobotsNoindex=on -d obeyHtmlRobotsNofollow=on -d cachePolicy=iffresh -d deleteold=off \
  --data-urlencode 'mustnotmatch=.*(login|signin|sign-in|register|account|basket|cart|checkout|/search|Special:|\?).*')  $1"; }
for s in \
 "https://en.wikipedia.org/wiki/ subpath 250000" "https://hi.wikipedia.org/wiki/ subpath 80000" "https://gu.wikipedia.org/wiki/ subpath 40000" \
 "https://bh.wikipedia.org/wiki/ subpath 10000" "https://en.wiktionary.org/wiki/ subpath 40000" "https://simple.wikipedia.org/wiki/ subpath 40000" \
 "https://www.bbc.com/news/ subpath 30000" "https://www.bbc.com/hindi/ subpath 20000" "https://www.bbc.com/gujarati/ subpath 15000" \
 "https://www.thehindu.com/ domain 30000" "https://indianexpress.com/ domain 30000" "https://www.ndtv.com/ domain 30000" \
 "https://timesofindia.indiatimes.com/ domain 30000" "https://www.hindustantimes.com/ domain 30000" "https://www.livemint.com/ domain 15000" \
 "https://www.bhaskar.com/ domain 30000" "https://www.divyabhaskar.co.in/ domain 20000" "https://www.jagran.com/ domain 30000" \
 "https://www.amarujala.com/ domain 20000" "https://www.prabhatkhabar.com/ domain 20000" "https://navbharattimes.indiatimes.com/ domain 20000" \
 "https://www.gujaratsamachar.com/ domain 15000" "https://www.sandesh.com/ domain 15000" "https://www.livehindustan.com/ domain 20000" \
 "https://www.india.gov.in/ domain 20000" "https://www.mygov.in/ domain 10000" "https://state.bihar.gov.in/ domain 10000" \
 "https://gujaratindia.gov.in/ domain 10000" "https://www.digitalgujarat.gov.in/ domain 3000" "https://serviceonline.bihar.gov.in/ domain 3000" \
 "https://uidai.gov.in/ domain 5000" "https://www.incometax.gov.in/iec/foportal/ subpath 5000" "https://www.rbi.org.in/ domain 10000" \
 "https://mausam.imd.gov.in/ domain 5000" "https://www.mohfw.gov.in/ domain 5000" "https://ncert.nic.in/ domain 15000" \
 "https://www.nios.ac.in/ domain 5000" "https://swayam.gov.in/ domain 3000" "https://www.ncs.gov.in/ domain 3000" \
 "https://www.incredibleindia.gov.in/ domain 5000" "https://www.indianrail.gov.in/ domain 2000" "https://www.pmindia.gov.in/ domain 5000" \
 "https://www.espncricinfo.com/ domain 30000" "https://www.cricbuzz.com/ domain 15000" "https://www.olympics.com/en/news/ subpath 5000" \
 "https://www.hebbarskitchen.com/ domain 5000" "https://www.tarladalal.com/ domain 10000" "https://www.archanaskitchen.com/ domain 10000" \
 "https://www.reuters.com/ domain 20000" "https://apnews.com/ domain 20000" "https://www.theguardian.com/ domain 30000" \
 "https://www.investopedia.com/ domain 15000" "https://www.healthline.com/ domain 15000" "https://www.mayoclinic.org/ domain 10000" \
 "https://www.howstuffworks.com/ domain 15000" "https://www.wikihow.com/ domain 30000" "https://www.timeanddate.com/ domain 10000" \
 "https://stackoverflow.com/questions/ subpath 40000" "https://docs.github.com/en/ subpath 10000" "https://www.geeksforgeeks.org/ domain 30000" \
 "https://support.google.com/ domain 10000" "https://support.microsoft.com/en-us/ subpath 10000" "https://support.apple.com/en-gb/ subpath 10000" \
 "https://www.gsmarena.com/ domain 15000" "https://www.theverge.com/ domain 10000" "https://www.gadgets360.com/ domain 15000" \
 "https://www.lonelyplanet.com/ domain 10000" "https://www.makemytrip.com/blog/ subpath 3000" "https://www.holidify.com/ domain 10000" ; do
  set -- $s; crawl "$1" "$2" "$3"
done
# A guard: pause the crawler if the data disk drops under 10 GB free (checked every 10 minutes)
cat > /etc/systemd/system/yacy-diskguard.service <<EOF
[Unit]
Description=Pause HWL Search crawling when the data disk is nearly full
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'f=\$(df -BG --output=avail /mnt/launchpad-data | tail -1 | tr -dc 0-9); [ "\$f" -lt 10 ] && curl -s -o /dev/null --digest -u "admin:\$(sed -n "s/^YACY_ADMIN_PASS=//p" /etc/chausima-yacy.env)" "http://127.0.0.1:8090/Crawler_p.html?pauseCrawlJob=&jobType=localCrawl" || true'
EOF
cat > /etc/systemd/system/yacy-diskguard.timer <<EOF
[Unit]
Description=Check the data disk while HWL Search crawls
[Timer]
OnBootSec=5min
OnUnitActiveSec=10min
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload && systemctl enable --now yacy-diskguard.timer >/dev/null 2>&1 && echo "disk guard: on (pauses crawling under 10 GB free)"
echo "Started. Progress: sudo bash $(dirname "$0")/yacy-status.sh"
