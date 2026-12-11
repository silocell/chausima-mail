#!/usr/bin/env bash
# Brevo for Chausima: password-reset emails come from "Chausima Account <auth@chausima.com>", and email support at
# info@chausima.com opens again.
#   1. The sign-in service (Supabase) sends its emails (reset password, confirm, magic link) through Brevo,
#      from auth@chausima.com, shown as "Chausima Account".
#   2. Forgot? on auth.chausima.com sends a reset link; chausima.com/account lets every account (Launchpad ones too)
#      change its own password (current one checked first) and name, and the name shows on the Launchpad too.
#   3. info@chausima.com: the "support paused" filter is switched off, the paused emails go back to the Inbox for
#      the help desk, and the info@ logger starts again (mail-fix/pause-support.sh --resume).
# Before running: chausima.com is verified in Brevo (DNS records added at GoDaddy), the relay route in Chausima Mail
# Admin points at smtp-relay.brevo.com, and the auth@chausima.com mailbox exists.
# Asks for the Brevo SMTP login and the SMTP key. The key is typed into a hidden prompt and only written to
# /home/opc/supabase/.env (where the sign-in service reads it). It is never printed.
# Run (needs ssh -t for the hidden prompt):  sudo bash install.sh
# Undo the sign-in email part:  sudo cp /root/supabase.env.before-brevo /home/opc/supabase/.env  and restart auth.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE=$(cd "$(dirname "$0")" && pwd); SB=/home/opc/supabase; E=$SB/.env
say() { printf '\n== %s\n' "$*"; }

say "can this server reach Brevo?"
if timeout 8 bash -c 'exec 3<>/dev/tcp/smtp-relay.brevo.com/587' 2>/dev/null; then echo "port 587 to Brevo: open"
else echo "port 587 to Brevo: BLOCKED - nothing changed. (Oracle may block it; tell Claude.)"; exit 1; fi

say "Brevo SMTP details (Brevo > your name, top right > SMTP & API > SMTP)"
[ -t 0 ] || { echo "No keyboard here - run it with  ssh -t  so the hidden prompt works. Nothing changed."; exit 1; }
read -r -p "SMTP login (looks like 1a2b3c@smtp-brevo.com): " BUSER
case "$BUSER" in *@*) ;; *) echo "That doesn't look like the SMTP login. Nothing changed."; exit 1;; esac
read -r -s -p "SMTP key (hidden, paste it and press Enter): " BKEY; echo
[ ${#BKEY} -ge 20 ] || { echo "That key looks too short. Nothing changed."; exit 1; }

say "checking the key with Brevo (it isn't shown)"
python3 - "$BUSER" <<'PY' 3<<<"$BKEY" || { unset BKEY; echo "Nothing changed."; exit 1; }
import os, smtplib, ssl, sys
key = os.fdopen(3).read().rstrip("\n")
try:
    s = smtplib.SMTP("smtp-relay.brevo.com", 587, timeout=20); s.starttls(context=ssl.create_default_context())
    s.login(sys.argv[1], key); s.quit(); print("Brevo accepted the login and key")
except smtplib.SMTPAuthenticationError:
    sys.exit("Brevo said the login or key isn't right. Make a new SMTP key and try again.")
except Exception as e:
    sys.exit("Couldn't talk to Brevo: " + type(e).__name__)
PY

say "sign-in emails: Chausima Account <auth@chausima.com> through Brevo"
cp $E /root/supabase.env.before-brevo; chmod 600 /root/supabase.env.before-brevo
python3 - "$E" "$BUSER" <<'PY' 3<<<"$BKEY"
import os, re, sys
p, user = sys.argv[1], sys.argv[2]; key = os.fdopen(3).read().rstrip("\n")
want = {"SMTP_ADMIN_EMAIL": "auth@chausima.com", "SMTP_HOST": "smtp-relay.brevo.com", "SMTP_PORT": "587",
        "SMTP_USER": user, "SMTP_PASS": key, "SMTP_SENDER_NAME": "Chausima Account"}
s = open(p).read()
for k, v in want.items():
    line = f'{k}="{v}"' if " " in v else f"{k}={v}"
    s, n = re.subn(rf"(?m)^{k}=.*$", lambda m: line, s)
    if not n: s = s.rstrip("\n") + "\n" + line + "\n"
open(p, "w").write(s); print("saved (the key is in the sign-in service's settings file only)")
PY
unset BKEY
chmod 600 $E 2>/dev/null || true; chown opc:opc $E 2>/dev/null || true
( cd $SB && docker compose up -d --no-deps auth >/dev/null 2>&1 ) && echo "sign-in service restarted"
sleep 4
docker ps --filter name=supabase-auth --format '{{.Names}}: {{.Status}}'

say "sign-in page: Forgot? now sends a reset link"
install -m 644 "$HERE/../auth/site/index.html" /srv/hwl-signin/index.html && chcon -t httpd_sys_content_t /srv/hwl-signin/index.html 2>/dev/null || true
echo "auth.chausima.com updated"

say "Chausima ID: everyone changes their own password and name (chausima.com/account)"
FN=$SB/volumes/functions/chausima-id
if [ -d $FN ]; then
  cp "$HERE/../chausima-id/chausima-id/index.ts" "$HERE/../chausima-id/chausima-id/names.ts" $FN/ && chmod 644 $FN/*.ts
  ( cd $SB && docker compose up -d --force-recreate --no-deps functions >/dev/null 2>&1 || docker restart supabase-edge-functions >/dev/null ) && echo "updated"
else echo "Chausima ID isn't installed here - skipped"; fi

say "info@chausima.com: open support again"
if [ -s /etc/chausima-logger.env ]; then bash "$HERE/../mail-fix/pause-support.sh" --resume
else echo "info@'s login isn't on this server (/etc/chausima-logger.env) - skipped"; fi

say "test (optional)"
read -r -p "Send a test 'reset your password' email to your own Launchpad address (blank to skip): " TO
if [ -n "$TO" ]; then
  ANON=$(sed -n 's/^ANON_KEY=//p' $E | tr -d '"')
  code=$(curl -s -o /tmp/brevo-test.out -w '%{http_code}' -X POST "http://127.0.0.1:8000/auth/v1/recover?redirect_to=https://auth.chausima.com/%3Freset%3D1" \
    -H "apikey: $ANON" -H "content-type: application/json" --data "$(python3 -c 'import json,sys;print(json.dumps({"email":sys.argv[1]}))' "$TO")")
  if [ "$code" = 200 ]; then echo "Sent. Check $TO (and junk). It should come from Chausima Account <auth@chausima.com>."
  else echo "The sign-in service said $code:"; head -c 300 /tmp/brevo-test.out; echo; docker logs supabase-auth --tail 15 2>&1 | grep -iE 'smtp|mail|error' | sed -E 's/[A-Za-z0-9._%+-]+@/•••@/g' | tail -6; fi
  rm -f /tmp/brevo-test.out
fi
echo; echo "done"
