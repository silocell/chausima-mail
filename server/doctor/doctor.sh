#!/usr/bin/env bash
# READ-ONLY health report of HEH-Live for Claude. Changes nothing.
# Written to a random address on net.chausima.com that deletes itself after 1 hour. Email addresses are
# masked, and no passwords, keys or .env values are read out (only setting NAMES and mail hosts).
#   Run:  sudo bash doctor.sh      then tell Claude the code it prints
set -u
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
R=$(openssl rand -hex 16); OUT=/srv/hwl-net/doctor-$R.txt
mask() { sed -E 's/[A-Za-z0-9._%+-]+@([A-Za-z0-9.-]+)/•••@\1/g; s/(pass(word)?|secret|token|key)[^ ]*[=:] *[^ ,]+/\1=•••/Ig'; }
code() { curl -s -o /dev/null -m 12 -w '%{http_code} %{time_total}s' "$1" 2>/dev/null || echo "no answer"; }
port() { timeout 7 bash -c "</dev/tcp/$1/$2" 2>/dev/null && echo open || echo BLOCKED; }
{
echo "### HEH-Live doctor  $(date -u '+%F %T UTC')"
echo "up: $(uptime -p)   load: $(cut -d' ' -f1-3 /proc/loadavg)   cores: $(nproc)"
free -h | sed -n '1,2p'
df -h / /mnt/launchpad-data 2>/dev/null | awk '{print $1, $4" free", $5" used", $6}'
echo; echo "### sleep mode / lockdown"
/usr/local/bin/hwl-sleep now 2>/dev/null | head -3 || echo "(no hwl-sleep)"
ls -l /var/lib/hwl-admin/lockdown* 2>/dev/null || echo "no lockdown file"
echo; echo "### containers that are NOT running"
docker ps -a --format '{{.Names}}\t{{.Status}}' | grep -v '\tUp ' || echo "(all running)"
echo; echo "### containers running: $(docker ps -q | wc -l) of $(docker ps -aq | wc -l)"
docker ps --format '{{.Names}}\t{{.Status}}' | sort | head -60
echo; echo "### failed systemd services"
systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' || true
for u in caddy chausima-info-logger hwl-admin hwl-emergency hwl-apikeys hwl-search-grow chausima-id docker; do
  printf '%-24s %s\n' "$u" "$(systemctl is-active $u 2>/dev/null)"; done
echo; echo "### websites (code, time)"
for u in https://civilinitiatives.org/ https://chausima.com/ https://auth.chausima.com/ https://auth.chausima.com/auth/v1/health \
  https://auth.chausima.com/search/v1?query=test https://mail.chausima.com/jmap/session https://suite.chausima.com/ \
  https://design.chausima.com/ https://send.chausima.com/ https://board.chausima.com/ https://net.chausima.com/ \
  https://hwlai.civilinitiatives.org/ https://maintenance.civilinitiatives.org/ https://status.civilinitiatives.org/; do
  printf '%-52s %s\n' "$u" "$(code "$u")"; done
echo; echo "### can the server send mail out? (outgoing ports)"
echo "port 25 to Gmail (direct sending): $(port gmail-smtp-in.l.google.com 25)"
echo "port 587 to Oracle Email Delivery: $(port smtp.email.uk-london-1.oci.oraclecloud.com 587)"
echo "port 587 to Brevo: $(port smtp-relay.brevo.com 587)"
echo "port 587 to SMTP2GO: $(port mail.smtp2go.com 587)"
echo; echo "### which mail relay is set (hosts only)"
SC=$(ls -d /mnt/launchpad-data/stalwart/etc 2>/dev/null)/config.toml
[ -f "$SC" ] && grep -nE '^\s*(\[queue\.|\[remote\.|address|port|protocol|tls\.implicit|queue\.outbound\.next-hop|next-hop|route)' "$SC" | grep -viE 'secret|password' | head -30 | mask || echo "(Stalwart keeps its settings in its database)"
docker exec stalwart sh -c 'ls /opt/stalwart*/etc 2>/dev/null' 2>/dev/null | head -3
grep -oE '^(SMTP_HOST|SMTP_PORT|SMTP_SENDER_NAME|ENABLE_EMAIL_AUTOCONFIRM|SMTP_ADMIN_EMAIL)=.*' /home/opc/supabase/.env 2>/dev/null | mask
echo; echo "### mail: delivery events, last 24 hours"
L=/mnt/launchpad-data/stalwart/logs
cat $L/stalwart.log.$(date -u +%F) $L/stalwart.log.$(date -u -d yesterday +%F) 2>/dev/null | grep -oE '\((delivery|queue)\.[a-z.-]+\)' | sort | uniq -c | sort -rn | head -15
echo; echo "### mail: last 15 delivery problems"
cat $L/stalwart.log.$(date -u -d yesterday +%F) $L/stalwart.log.$(date -u +%F) 2>/dev/null | grep -E '\((delivery|queue)\.[a-z.-]+\)' | grep -iE 'fail|error|reject|limit|defer|temp|perm|refus' | tail -15 | cut -c1-400 | mask
echo; echo "### mail: who sent the most, last 24 hours (domains only)"
cat $L/stalwart.log.$(date -u +%F) $L/stalwart.log.$(date -u -d yesterday +%F) 2>/dev/null | grep -E '\(queue\.queue-message' | grep -oE 'from = "[^"]+"' | sed -E 's/from = "[^@"]*@?/from @/' | sort | uniq -c | sort -rn | head -10
cat $L/stalwart.log.$(date -u +%F) 2>/dev/null | grep -E '\(queue\.queue-message' | grep -oE 'from = "[^"@]+@' | sed 's/from = "//' | sort | uniq -c | sort -rn | head -8 | sed -E 's/([0-9]+) (.).*@/\1 \2•••@/'
echo; echo "### info@ logger: last 12 lines"
journalctl -u chausima-info-logger -n 12 --no-pager -o cat 2>/dev/null | mask
grep -oE '^LOG_TO=.*' /etc/chausima-logger.env 2>/dev/null | mask
echo; echo "### YaCy"
docker ps -a --filter name=yacy --format '{{.Names}}: {{.Status}}'
echo; echo "### last 20 lines of the Caddy log errors"
journalctl -u caddy -n 200 --no-pager -o cat 2>/dev/null | grep -iE '"level":"error"' | tail -20 | cut -c1-300 | mask
} > $OUT 2>&1
chmod 644 $OUT; chcon -t httpd_sys_content_t $OUT 2>/dev/null || true
systemd-run --on-active=1h --unit=doctor-cleanup-$R /bin/rm -f $OUT >/dev/null 2>&1 || (sleep 3600; rm -f $OUT) &
echo "Done ($(wc -l < $OUT) lines). Tell Claude this code: $R"
