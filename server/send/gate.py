#!/usr/bin/env python3
"""Launchpad Send's door: on send.civilinitiatives.org, creating a link needs a signed-in Launchpad account.
Caddy asks this (forward_auth) before passing on a request that creates something (saveSecret, saveFile, request);
opening a link someone sent you never comes here.

It reads the Launchpad's sign-in cookie (shared across *.civilinitiatives.org), checks the sign-in's signature and
expiry, and records who created something and when, in /var/log/chz-send/created.log (account, email, what kind,
size, address). It can't record what was sent: Send never sees it unencrypted. Records older than 30 days are removed.
Each account can create up to SEND_PER_DAY things a day (pieces of one big file count once).

/signed-in only checks the sign-in (Launchpad Board uses it for live sessions); nothing is recorded or counted.

Listens on 127.0.0.1:8723. Python standard library only.
"""
import base64, hashlib, hmac, http.server, json, os, re, threading, time, urllib.parse

JWT_SECRET = os.environ.get("JWT_SECRET", "")
PER_DAY = int(os.environ.get("SEND_PER_DAY", "60"))
LOG_DIR = os.environ.get("SEND_LOG_DIR", "/var/log/chz-send")
PORT = int(os.environ.get("SEND_GATE_PORT", "8723"))
lock = threading.Lock()
counts = {}                         # (person, day) -> creations


def b64d(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def session_token(cookie_header):
    """The access token from the Launchpad's sign-in cookie (possibly split into .0, .1, ... pieces)."""
    jar = {}
    for part in (cookie_header or "").split(";"):
        k, _, v = part.strip().partition("=")
        if k:
            jar[k] = v
    for name in sorted(k for k in jar if re.fullmatch(r"sb-[\w-]+-auth-token", k)) or [None]:
        bases = [name] if name else sorted({re.sub(r"\.\d+$", "", k) for k in jar if re.fullmatch(r"sb-[\w-]+-auth-token\.\d+", k)})
        for base in bases:
            if base in jar:
                raw = jar[base]
            else:
                raw, i = "", 0
                while f"{base}.{i}" in jar:
                    raw += jar[f"{base}.{i}"]; i += 1
            try:
                val = urllib.parse.unquote(raw)
                if val.startswith("base64-"):
                    val = b64d(val[7:]).decode()
                tok = json.loads(val).get("access_token")
                if tok:
                    return tok
            except Exception:
                continue
    return None


def check(tok):
    """(user id, email) for a valid, unexpired Launchpad sign-in, else None."""
    try:
        h, p, sig = tok.split(".")
        if json.loads(b64d(h)).get("alg") != "HS256" or not JWT_SECRET:
            return None
        good = hmac.new(JWT_SECRET.encode(), (h + "." + p).encode(), hashlib.sha256).digest()
        if not hmac.compare_digest(good, b64d(sig)):
            return None
        c = json.loads(b64d(p))
    except Exception:
        return None
    if c.get("exp", 0) < time.time() or c.get("role") != "authenticated" or not c.get("sub"):
        return None
    return str(c["sub"]), str(c.get("email") or "")


def record(line):
    os.makedirs(LOG_DIR, exist_ok=True)
    day = time.strftime("%Y-%m-%d", time.gmtime())
    with lock:
        with open(os.path.join(LOG_DIR, f"created-{day}.log"), "a") as f:
            f.write(line + "\n")


def tidy():
    while True:
        cut = time.time() - 30 * 86400
        try:
            for f in os.listdir(LOG_DIR):
                p = os.path.join(LOG_DIR, f)
                if f.startswith("created-") and os.path.getmtime(p) < cut:
                    os.remove(p)
        except OSError:
            pass
        with lock:
            today = time.strftime("%Y-%m-%d", time.gmtime())
            for k in [k for k in counts if k[1] != today]:
                counts.pop(k, None)
        time.sleep(3600)


class Gate(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def answer(self, code, msg=""):
        b = json.dumps({"status": "error", "reason": msg} if code != 200 else {"ok": True}).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        if self.path == "/health":
            return self.answer(200)
        tok = session_token(self.headers.get("Cookie", ""))
        who = check(tok) if tok else None
        if not who:
            return self.answer(401, "Sign in on the Homework Launchpad to send something.")
        if self.path.startswith("/signed-in"):      # Launchpad Board's live sessions: just signed in, nothing recorded
            return self.answer(200)
        uri = self.headers.get("X-Forwarded-Uri", "")
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(uri).query)
        piece = "u" in q and (q.get("i") or ["0"])[0] != "0"        # a later piece of a big file: already counted
        if not piece:
            day = time.strftime("%Y-%m-%d", time.gmtime())
            with lock:
                n = counts.get((who[0], day), 0)
                if n >= PER_DAY:
                    return self.answer(429, f"You've sent {PER_DAY} things today. More tomorrow!")
                counts[(who[0], day)] = n + 1
            kind = urllib.parse.urlsplit(uri).path.rsplit("/", 1)[-1][:20]
            ip = (self.headers.get("X-Forwarded-For", "") or "").split(",")[0].strip()[:45]
            size = re.sub(r"\D", "", self.headers.get("Content-Length", "") or "")[:12]
            record("\t".join([time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), who[0], who[1][:120], kind, size or "-", ip or "-"]))
        self.answer(200)


if __name__ == "__main__":
    threading.Thread(target=tidy, daemon=True).start()
    print("Launchpad Send door on 127.0.0.1:%d, %d a day each" % (PORT, PER_DAY), flush=True)
    http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Gate).serve_forever()
