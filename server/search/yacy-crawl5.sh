#!/usr/bin/env bash
# Chausima Search, round 5: any website. Rounds 1-4 crawled chosen sites; this one starts from web directories
# and "most visited" lists and follows links out to ANY site (YaCy's "wide" range), taking up to 100 pages from
# each site it reaches, so the index spreads across many thousands of sites. Still our own private index
# (no peer-to-peer), robots.txt and noindex obeyed, no logins or search pages. Runs for days; the disk guard
# from round 4 pauses it under 10 GB free.            Run:  sudo bash yacy-crawl5.sh
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
FREE=$(df -BG --output=avail /mnt/launchpad-data | tail -1 | tr -dc 0-9)
[ "${FREE:-0}" -ge 30 ] || { echo "Only ${FREE} GB free on the data disk - need 30 GB. Nothing started."; exit 1; }
PW=$(sed -n 's/^YACY_ADMIN_PASS=//p' /etc/chausima-yacy.env)
code(){ curl -s -o /dev/null -w '%{http_code}' --digest -u "admin:$PW" -G "http://127.0.0.1:8090/$1" "${@:2}"; }
echo "speed: $(code Crawler_p.html -d crawlingPerformance=custom -d customPPM=1200)"
wide(){ echo "$(code Crawler_p.html -d crawlingstart=1 -d crawlingMode=url --data-urlencode "crawlingURL=$1" -d range=wide \
  -d "crawlingDepth=$2" -d crawlingDomMaxCheck=on -d crawlingDomMaxPages=100 -d crawlingQ=off -d indexText=on -d indexMedia=off \
  -d storeHTCache=off -d obeyHtmlRobotsNoindex=on -d obeyHtmlRobotsNofollow=on -d cachePolicy=iffresh -d deleteold=off \
  --data-urlencode 'mustnotmatch=.*(login|signin|sign-in|register|account|basket|cart|checkout|/search|Special:|\?|\.(zip|exe|dmg|iso|mp4|mp3)$).*')  $1"; }
# web directories and lists of popular sites: each page links out to hundreds of sites
for u in \
 https://curlie.org/en/Arts https://curlie.org/en/Business https://curlie.org/en/Computers https://curlie.org/en/Games \
 https://curlie.org/en/Health https://curlie.org/en/Home https://curlie.org/en/News https://curlie.org/en/Recreation \
 https://curlie.org/en/Reference https://curlie.org/en/Regional/Asia/India https://curlie.org/en/Science \
 https://curlie.org/en/Shopping https://curlie.org/en/Society https://curlie.org/en/Sports \
 https://curlie.org/en/World/Hindi https://curlie.org/en/World/Gujarati \
 https://en.wikipedia.org/wiki/List_of_most-visited_websites https://en.wikipedia.org/wiki/List_of_online_marketplaces \
 https://en.wikipedia.org/wiki/List_of_newspapers_in_India https://en.wikipedia.org/wiki/List_of_social_networking_services \
 https://en.wikipedia.org/wiki/List_of_universities_in_India https://en.wikipedia.org/wiki/List_of_Indian_government_websites \
 https://en.wikipedia.org/wiki/List_of_online_video_platforms https://en.wikipedia.org/wiki/List_of_search_engines \
 https://en.wikipedia.org/wiki/List_of_largest_Internet_companies https://en.wikipedia.org/wiki/List_of_companies_of_India \
 https://news.ycombinator.com/ https://lobste.rs/ ; do
  wide "$u" 2
done
echo "Started. Progress: sudo bash $(dirname "$0")/yacy-status.sh"
