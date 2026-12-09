#!/usr/bin/env bash
# Pause (or resume) email support at info@chausima.com, until a new sending service (Brevo) is set up.
#   Paused: new email to info@ is filed into an "Paused support" folder instead of the Inbox, so the help desk
#   makes no tickets from it and nothing answers it; the info@ logger is stopped. Chausima Mail keeps working
#   for everyone else, and nothing is deleted or lost.
#   Resumed: the filter is switched off, the logger starts again, and the paused emails (not the automatic
#   delivery warnings) go back to the Inbox, so the help desk picks them up.
#   Run:  sudo bash pause-support.sh            Resume:  sudo bash pause-support.sh --resume
# Uses info@'s own login from /etc/chausima-logger.env; never prints it.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
[ -s /etc/chausima-logger.env ] || { echo "info@'s login isn't on this server (/etc/chausima-logger.env) - nothing changed"; exit 1; }
MODE=${1:-pause}
if [ "$MODE" = pause ]; then systemctl stop chausima-info-logger 2>/dev/null || true; fi

python3 - "$MODE" <<'PY'
import base64, json, sys, urllib.request
mode = sys.argv[1]
cfg = dict(l.split("=", 1) for l in open("/etc/chausima-logger.env").read().splitlines() if "=" in l)
auth = "Basic " + base64.b64encode(f'{cfg["INFO_USER"]}:{cfg["INFO_PASS"]}'.encode()).decode()
BASE = "https://mail.chausima.com"
FOLDER = "Paused support"
SIEVE = 'require ["fileinto", "mailbox"];\r\n# Email support is paused: keep new mail out of the Inbox (and so out of the help desk)\r\nfileinto :create "Paused support";\r\nstop;\r\n'

def req(url, data=None, ctype="application/json"):
    r = urllib.request.Request(url, data=data, headers={"Authorization": auth, "Content-Type": ctype})
    with urllib.request.urlopen(r, timeout=30) as f:
        return json.loads(f.read() or b"{}")
s = req(BASE + "/jmap/session")
acct = s["primaryAccounts"]["urn:ietf:params:jmap:mail"]
caps = s.get("capabilities", {})
api = s["apiUrl"]
def call(using, calls):
    return {c[2]: c[1] for c in req(api, json.dumps({"using": using, "methodCalls": calls}).encode())["methodResponses"]}
M = ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"]
S = ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:sieve"]
if "urn:ietf:params:jmap:sieve" not in caps:
    sys.exit("The mail server doesn't offer filters over JMAP - only the logger was stopped.")

boxes = call(M, [["Mailbox/get", {"accountId": acct, "properties": ["name", "role"]}, "b"]])["b"]["list"]
inbox = next(b["id"] for b in boxes if b.get("role") == "inbox")
paused = next((b["id"] for b in boxes if b["name"] == FOLDER), None)
scripts = call(S, [["SieveScript/get", {"accountId": acct}, "s"]])["s"]["list"]
mine = next((x for x in scripts if x.get("name") == "pause-support"), None)

if mode == "pause":
    if not paused:
        r = call(M, [["Mailbox/set", {"accountId": acct, "create": {"p": {"name": FOLDER}}}, "c"]])["c"]
        paused = r["created"]["p"]["id"]
    up = req(s["uploadUrl"].replace("{accountId}", acct), SIEVE.encode(), "application/sieve")
    if mine:
        r = call(S, [["SieveScript/set", {"accountId": acct, "update": {mine["id"]: {"blobId": up["blobId"]}},
                                          "onSuccessActivateScript": mine["id"]}, "x"]])["x"]
    else:
        r = call(S, [["SieveScript/set", {"accountId": acct, "create": {"n": {"name": "pause-support", "blobId": up["blobId"]}},
                                          "onSuccessActivateScript": "#n"}, "x"]])["x"]
    if r.get("notCreated") or r.get("notUpdated"):
        sys.exit("The filter wasn't accepted: " + json.dumps(r.get("notCreated") or r.get("notUpdated"))[:300])
    print(f'Paused: new email to info@ goes into "{FOLDER}". The help desk makes no tickets from it.')
else:
    if mine:
        call(S, [["SieveScript/set", {"accountId": acct, "onSuccessDeactivateScript": True,
                                      "update": {mine["id"]: {"name": "pause-support"}}}, "x"]])
    moved = skipped = 0
    if paused:
        ids = call(M, [["Email/query", {"accountId": acct, "filter": {"inMailbox": paused}, "limit": 500}, "q"]])["q"]["ids"]
        if ids:
            got = call(M, [["Email/get", {"accountId": acct, "ids": ids, "properties": ["from", "subject"]}, "g"]])["g"]["list"]
            back = {}
            for m in got:
                frm = ((m.get("from") or [{}])[0].get("email") or "").lower()
                auto = frm.split("@")[0] in ("mailer-daemon", "postmaster") or (m.get("subject") or "").lower().startswith(("warning: delay", "undelivered", "delivery status"))
                if auto: skipped += 1; continue
                back[m["id"]] = {f"mailboxIds/{paused}": None, f"mailboxIds/{inbox}": True}
            if back:
                call(M, [["Email/set", {"accountId": acct, "update": back}, "u"]]); moved = len(back)
    print(f"Resumed: the filter is off; {moved} paused emails went back to the Inbox for the help desk"
          + (f", {skipped} automatic delivery warnings left in \"{FOLDER}\"" if skipped else "") + ".")
PY

if [ "$MODE" = --resume ] || [ "$MODE" = resume ]; then
  systemctl start chausima-info-logger && echo "info@ logger: running again"
else
  echo "info@ logger: stopped (it starts again with --resume)"
fi
