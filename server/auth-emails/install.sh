#!/usr/bin/env bash
# Chausima Account emails: the sign-in service (Supabase) sends proper, branded emails instead of its plain 3-line ones.
#   Reset password, confirm email, sign-in link, change of email and invite. The designs live on chausima.com/email/
#   (the sign-in service reads them from there), the subjects are set here, and every link goes to auth.chausima.com.
# Safe to re-run. Keeps a copy of the old settings. Never touches the firewall.
#   Run:  sudo bash install.sh
#   Undo: sudo cp /root/supabase-compose.before-auth-emails.yml /home/opc/supabase/docker-compose.yml
#         cd /home/opc/supabase && sudo docker compose up -d --no-deps auth
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
SB=/home/opc/supabase; C=$SB/docker-compose.yml; E=$SB/.env
BASE=https://chausima.com/email

echo "== the designs are online"
for t in recovery confirmation magic_link email_change invite; do
  c=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/$t.html")
  echo "$t: $c"; [ "$c" = 200 ] || { echo "Not online yet (GitHub Pages can take a few minutes). Nothing changed - try again soon."; exit 1; }
done

echo "== sign-in service settings"
cp $C /root/supabase-compose.before-auth-emails.yml
python3 - "$C" "$BASE" <<'PY'
import re, sys
p, base = sys.argv[1], sys.argv[2]
s = open(p).read()
# take out an earlier copy of our block, so re-running doesn't double it
s = re.sub(r"(?ms)^[ \t]*# chausima-account-emails start.*?# chausima-account-emails end\n", "", s)
m = re.search(r"(?m)^([ \t]+)GOTRUE_SMTP_SENDER_NAME:.*\n", s)
if not m:
    sys.exit("Couldn't find the sign-in service's email settings in docker-compose.yml - nothing changed")
ind = m.group(1)
subjects = {
  "RECOVERY": "Reset your Chausima Account password",
  "CONFIRMATION": "Confirm your Chausima Account",
  "MAGIC_LINK": "Your Chausima Account sign-in link",
  "EMAIL_CHANGE": "Confirm your new email for your Chausima Account",
  "INVITE": "You're invited to Chausima",
}
lines = [f"{ind}# chausima-account-emails start"]
for k, subj in subjects.items():
    lines.append(f'{ind}GOTRUE_MAILER_TEMPLATES_{k}: "{base}/{k.lower()}.html"')
    lines.append(f'{ind}GOTRUE_MAILER_SUBJECTS_{k}: "{subj}"')
lines.append(f"{ind}# chausima-account-emails end")
s = s[:m.end()] + "\n".join(lines) + "\n" + s[m.end():]
open(p, "w").write(s)
print("added the 5 email designs and subjects")
PY
if ! ( cd $SB && docker compose config -q ) 2>/dev/null; then
  cp /root/supabase-compose.before-auth-emails.yml $C; echo "The settings file didn't check out - put the old one back. Nothing changed."; exit 1
fi
( cd $SB && docker compose up -d --no-deps auth >/dev/null 2>&1 ) && echo "sign-in service restarted"
sleep 5
docker ps --filter name=supabase-auth --format '{{.Names}}: {{.Status}}'
docker exec supabase-auth env 2>/dev/null | grep -c '^GOTRUE_MAILER_TEMPLATES_' | sed 's/^/email designs in use: /'

echo "== sign-in page: Forgot password? on the first step too"
HERE=$(cd "$(dirname "$0")" && pwd)
install -m 644 "$HERE/../auth/site/index.html" /srv/hwl-signin/index.html && chcon -t httpd_sys_content_t /srv/hwl-signin/index.html 2>/dev/null || true
echo "auth.chausima.com updated"

echo "== test (optional)"
if [ -t 0 ]; then
  read -r -p "Send a test reset email to your own address (blank to skip): " TO
  if [ -n "$TO" ]; then
    ANON=$(sed -n 's/^ANON_KEY=//p' $E | tr -d '"')
    code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:8000/auth/v1/recover?redirect_to=https://auth.chausima.com/%3Freset%3D1" \
      -H "apikey: $ANON" -H "content-type: application/json" --data "$(python3 -c 'import json,sys;print(json.dumps({"email":sys.argv[1]}))' "$TO")")
    [ "$code" = 200 ] && echo "Asked. If $TO has an account, the new-look email arrives in a minute." || echo "The sign-in service said $code (wait a minute between tries)."
  fi
fi
echo; echo "done"
