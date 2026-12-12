#!/usr/bin/env python3
"""Set a Chausima Mail account's password from the server (for when Mail Admin's form doesn't keep it).
Asks for the mail admin's sign-in and the new password in hidden prompts.
Forgot the ADMIN password? Add --recovery: the mail server is paused for a minute while a recovery copy starts with
a one-time key that only this script knows, the admin password is set, then everything goes back to normal. Nothing is printed, saved or logged.
Uses Stalwart's own management API (x:Account), so the server hashes and stores the password itself.
  Add --show to see what you type (each line wipes itself after Enter).
  Run (needs a keyboard, so ssh -t):  sudo python3 set-password.py            (asks which account; default auth)
"""
import base64, getpass, json, sys, urllib.request, urllib.error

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

BASE = "http://127.0.0.1:8080"
USING = ["urn:ietf:params:jmap:core", "urn:stalwart:jmap"]

def call(auth, calls, path="/jmap/", using=USING, base=None):
    base = base or BASE
    body = json.dumps({"using": using, "methodCalls": calls}).encode()
    rq = urllib.request.Request(base + path, data=body, method="POST",
                                headers={"Authorization": auth, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(rq, timeout=20) as r: return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        try: d = json.loads(e.read() or b"{}")
        except Exception: d = {}
        return e.code, d
    except Exception as e:
        return 0, {"detail": type(e).__name__}

def basic(u, p): return "Basic " + base64.b64encode(f"{u}:{p}".encode()).decode()

def mgmt(auth, calls):
    """Try /jmap/ then /api (the docs show both)."""
    for path in ("/jmap/", "/api"):
        st, d = call(auth, calls, path)
        if st == 200 and "methodResponses" in d: return d["methodResponses"]
        last = (path, st, d.get("detail") or d.get("title") or d.get("type") or "")
    sys.exit(f"The mail server didn't take the request ({last[0]}: {last[1]} {last[2]}). Nothing changed.")

def first(res, tag):
    for name, args, t in res:
        if t == tag:
            if name == "error": sys.exit(f"The mail server said: {args.get('type')} {args.get('description','')}. Nothing changed.")
            return args
    return {}

if not sys.stdin.isatty(): sys.exit("No keyboard here - run it with  ssh -t  so the hidden prompts work. Nothing changed.")
RECOVERY = "--recovery" in sys.argv
if RECOVERY:
    import recovery   # forgot the admin password: a short-lived recovery copy of the mail server lets us in
    who = (input("Account to set the password for [admin]: ").strip() or "admin").split("@")[0].lower()
    A, BASE = recovery.start()
    import atexit; atexit.register(recovery.finish)
else:
    who = (input("Account to set the password for [auth]: ").strip() or "auth").split("@")[0].lower()
    admin = input("Mail admin username [admin]: ").strip() or "admin"
    apw = secret("Mail admin password (hidden): ")
    A = basic(admin, apw); del apw

# find the account
res = mgmt(A, [["x:Account/query", {}, "q"], ["x:Account/get", {"#ids": {"resultOf": "q", "name": "x:Account/query", "path": "/ids"},
                                                                   "properties": ["name", "credentials"]}, "g"]])
first(res, "q"); g = first(res, "g")
acct = next((a for a in g.get("list", []) if str(a.get("name", "")).lower() == who), None)
if not acct:
    names = ", ".join(sorted(str(a.get("name")) for a in g.get("list", [])))
    sys.exit(f"No account called '{who}' (found: {names}). Nothing changed.")
creds = acct.get("credentials") or {}
if isinstance(creds, list): creds = {str(i): c for i, c in enumerate(creds)}
key = next((k for k, c in creds.items() if (c or {}).get("@type") == "Password"), None)
print(f"Found '{who}'. Password saved on it now: {'yes' if key else 'NO'}  (other sign-in items: {sum(1 for k in creds if k != key)})")

p1 = secret(f"New password for {who}@ (hidden): "); p2 = secret("Type it again (hidden): ")
if p1 != p2: sys.exit("They don't match. Nothing changed.")
if len(p1) < 10: sys.exit("Use at least 10 characters. Nothing changed.")
if key is None: key = str(max([int(k) for k in creds if str(k).isdigit()] + [-1]) + 1)

res = mgmt(A, [["x:Account/set", {"update": {acct["id"]: {f"credentials/{key}": {"@type": "Password", "secret": p1}}}}, "s"]])
s = first(res, "s")
if acct["id"] not in (s.get("updated") or {}):
    why = (s.get("notUpdated") or {}).get(acct["id"], {})
    sys.exit(f"The mail server didn't save it: {why.get('type','')} {why.get('description','')}. Nothing changed.")
print("Saved.")

if RECOVERY:
    recovery.finish()   # back to the normal mail server
    st, d = call(basic(who, p1), [["x:Account/query", {}, "q"]], "/jmap/", USING, "http://127.0.0.1:8080")
    if st != 200: st, d = call(basic(who + "@chausima.com", p1), [["x:Account/query", {}, "q"]], "/jmap/", USING, "http://127.0.0.1:8080")
    print("Check: " + (f"{who} signs in to the mail server as admin again. Done." if st == 200 else f"the mail server answered {st} - try Mail Admin with the new password, or tell Claude."))
    sys.exit(0)

# prove it: the account signs in and can read its mailboxes
U = basic(who + "@chausima.com", p1); del p1, p2
st, d = call(U, [["Mailbox/get", {"ids": []}, "m"]], "/jmap/", ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"])
if st == 401:
    print("Check: the mail server still says no for the full address. Try signing in to Mail as just '" + who + "' or tell Claude.")
elif st == 200:
    print(f"Check: {who}@chausima.com signs in and can read its mail. Done.")
else:
    print(f"Check: the mail server answered {st} ({d.get('detail','')}). Try signing in to Mail.")
