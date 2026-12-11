#!/usr/bin/env bash
# Why can't someone sign in to Chausima Mail? Read-only: shows the mail server's last sign-in events
# (addresses shortened to their first letter, the end of each internet address hidden). Changes nothing.
#   Run:  sudo bash why-signin.sh            (last 60 minutes)   or   sudo bash why-signin.sh 180
MIN=${1:-60}
L=/mnt/launchpad-data/stalwart/logs
mask() { sed -E 's/"([a-zA-Z0-9])[a-zA-Z0-9._%+-]*@/"\1•••@/g; s/([0-9]+\.[0-9]+\.[0-9]+)\.[0-9]+/\1.x/g; s/(secret|password|token)[^,]*/\1 = •••/Ig'; }
echo "== mail server"; docker ps -a --filter name=stalwart --format '{{.Names}}: {{.Status}}'
echo; echo "== sign-in events, last $MIN minutes"
since=$(date -u -d "-$MIN min" +%Y-%m-%dT%H:%M)
{ cat $L/stalwart.log.$(date -u +%F) 2>/dev/null; docker logs stalwart --since ${MIN}m 2>&1; } |
  awk -v s="$since" 'substr($1,1,16) >= s' |
  grep -E '\((auth|security)\.[a-z.-]+\)|banned|blocked|rate-limit|too many' |
  grep -oE '^[^ ]+ +[A-Z]+ +[^(]*\((auth|security)\.[a-z.-]+\).*' |
  sed -E 's/^([0-9T:-]{19})[^ ]* +/\1 /' | cut -c1-260 | mask | sort -u | tail -25
echo; echo "== how many of each, last $MIN minutes"
{ cat $L/stalwart.log.$(date -u +%F) 2>/dev/null; docker logs stalwart --since ${MIN}m 2>&1; } |
  awk -v s="$since" 'substr($1,1,16) >= s' | grep -oE '\((auth|security)\.[a-z.-]+\)' | sort | uniq -c | sort -rn
echo; echo "== addresses the mail server has blocked (if any)"
{ cat $L/stalwart.log.$(date -u +%F) 2>/dev/null; docker logs stalwart --since 24h 2>&1; } |
  grep -iE 'security\.(ip-blocked|authentication-ban|abuse-ban|scan-ban|loiter-ban)|ip.?blocked|banned' |
  grep -oE 'remoteIp = [0-9a-f.:]+' | sort | uniq -c | mask | tail -10
echo; echo "done (nothing was changed)"
