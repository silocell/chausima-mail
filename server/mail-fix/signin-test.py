#!/usr/bin/env python3
"""Does a mail account stay signed in? Sends the same small requests Chausima Mail sends (mailboxes, inbox,
starred), many times, quickly and in pairs like a browser, both through the website (Caddy) and straight to the
mail server, and shows which ones get turned down. Reads only - nothing is changed. The password is asked in a
hidden prompt and never printed or saved.
  Add --show to see what you type (each line wipes itself after Enter).
  Run (needs a keyboard, so ssh -t):  sudo python3 signin-test.py
"""
import base64, getpass, json, ssl, sys, time, urllib.request, urllib.error
from concurrent.futures import ThreadPoolExecutor

SHOW = "--show" in sys.argv
def secret(prompt):
    """Hidden prompt, or with --show: you see what you type, then the line wipes itself from the screen.
    A pasted extra space at either end is spotted and you're asked about it."""
    if SHOW:
        v = input(prompt.replace("(hidden)", "(shown, wipes after Enter)"))
        sys.stdout.write("\033[1A\033[2K\r" + prompt.split("(")[0].rstrip() + ": ••••••••  (wiped)\n"); sys.stdout.flush()
    else:
        v = getpass.getpass(prompt)
    if v != v.strip():
        if (input("That has a space at the start or end (often from pasting). Remove it? [Y/n]: ").strip().lower() or "y") == "y":
            v = v.strip()
    return v

ROUTES = {"website": "https://mail.chausima.com", "direct": "http://127.0.0.1:8080"}
USING = ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"]

def post(base, auth, calls):
    body = json.dumps({"using": USING, "methodCalls": calls}).encode()
    rq = urllib.request.Request(base + "/jmap/", data=body, method="POST",
                                headers={"Authorization": auth, "Content-Type": "application/json", "User-Agent": "chausima-signin-test"})
    t = time.time()
    try:
        with urllib.request.urlopen(rq, timeout=20, context=ssl.create_default_context()) as r:
            return r.status, "", time.time() - t
    except urllib.error.HTTPError as e:
        try: d = json.loads(e.read() or b"{}"); why = d.get("detail") or d.get("title") or ""
        except Exception: why = ""
        return e.code, why, time.time() - t
    except Exception as e:
        return 0, type(e).__name__, time.time() - t

if not sys.stdin.isatty(): sys.exit("No keyboard here - run it with  ssh -t . Nothing was tested.")
who = input("Account to test [auth@chausima.com]: ").strip() or "auth@chausima.com"
if "@" not in who: who += "@chausima.com"
auth = "Basic " + base64.b64encode(f"{who}:{secret('Its password (hidden): ')}".encode()).decode()

# the account id, from the session (straight to the server)
rq = urllib.request.Request(ROUTES["direct"] + "/jmap/session", headers={"Authorization": auth})
try:
    with urllib.request.urlopen(rq, timeout=15) as r: s = json.loads(r.read())
except urllib.error.HTTPError as e:
    sys.exit(f"The mail server turned down the password straight away ({e.code}). Check the password and try again.")
acct = (s.get("primaryAccounts") or {}).get("urn:ietf:params:jmap:mail")
print(f"session: signed in as {s.get('username')}  (mail account found: {'yes' if acct else 'NO'})")
if not acct: sys.exit("This account has no mailbox for Mail to read - that's the problem.")

CALLS = {
  "mailboxes": [["Mailbox/get", {"accountId": acct, "properties": ["name", "role"]}, "m"]],
  "inbox":     [["Email/query", {"accountId": acct, "filter": {"inMailbox": "x"}, "limit": 5}, "q"]],
  "starred":   [["Email/query", {"accountId": acct, "filter": {"hasKeyword": "$flagged"}, "limit": 5}, "q"]],
}
for route, base in ROUTES.items():
    print(f"\n== {route} ({base})")
    results = []
    with ThreadPoolExecutor(max_workers=2) as pool:
        jobs = []
        for i in range(12):
            for name in ("mailboxes", "starred"):
                jobs.append((i, name, pool.submit(post, base, auth, CALLS[name])))
        for i, name, f in jobs:
            st, why, dt = f.result(); results.append((i, name, st, why, dt))
    ok = sum(1 for r in results if r[2] == 200)
    print(f"   {ok} of {len(results)} worked")
    for i, name, st, why, dt in results:
        if st != 200: print(f"   #{i+1} {name}: {st} {why} ({dt:.1f}s)")
print("\ndone (nothing was changed)")
