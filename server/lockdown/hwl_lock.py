#!/usr/bin/env python3
"""HWL lockdown gate (auth.chausima.com/hwl-lock/, 127.0.0.1:8743).

The switch is the file /etc/hwl-lock/on (its content is the time lockdown began). HWL Admin's lockdown switch makes and
removes it; `sudo /usr/local/bin/hwl-lock-flag on|off` does the same from the server. While it exists:
  * every website the server hosts (every subdomain, every path) is answered by Caddy asking /hwl-lock/check; unless the
    visitor has a valid one-hour cookie they get the "Critical security error" page (503).
  * static sites (GitHub Pages) show the same screen through brand-intro.js, which asks /hwl-lock/state.json.
How to get in: on the lock screen type LOGIN (nothing shows), then the lockdown passphrase, then Enter. The passphrase is
sent only over HTTPS in an Authorization header (Caddy never logs that), checked against an scrypt hash, and answered with
a signed token that the page keeps as a cookie for one hour. It stops working when lockdown is switched on again.
Protection: 5 wrong tries from one address in 10 minutes bans it for an hour; 30 wrong tries anywhere in an hour closes
unlocking for an hour. The passphrase is chosen by Shiv on the server: sudo /usr/local/bin/hwl-lock-pin. It is never stored in plain text.
"""
import hashlib, hmac, http.server, json, os, re, secrets, threading, time

PORT = int(os.environ.get("HWL_LOCK_PORT", "8743"))
FLAG = os.environ.get("HWL_LOCK_FLAG", "/etc/hwl-lock/on")
SECRET_DIR = os.environ.get("HWL_LOCK_SECRETS", "/etc/hwl-lock-secret")
SCREEN_JS = os.environ.get("HWL_LOCK_JS", "/usr/local/lib/hwl-lock/lock-screen.js")
HOUR = 3600
ORIGIN = re.compile(r"^https://([a-z0-9-]+\.)*(chausima\.com|civilinitiatives\.org)$|^https://hehs-live\.duckdns\.org$")
GLOCK = threading.Lock()
fails, banned, closed_until = {}, {}, [0.0]


def key():
    return open(os.path.join(SECRET_DIR, "key"), "rb").read().strip()


def epoch():
    try:
        return int(open(FLAG).read().strip() or "0") or int(os.stat(FLAG).st_mtime)
    except FileNotFoundError:
        return 0
    except (ValueError, OSError):
        try: return int(os.stat(FLAG).st_mtime)
        except OSError: return 0


def sign(exp, rnd, ep):
    return hmac.new(key(), f"{exp}.{rnd}.{ep}".encode(), hashlib.sha256).hexdigest()[:32]


def make_token(ep):
    exp, rnd = int(time.time()) + HOUR, secrets.token_hex(8)
    return f"v1.{exp}.{rnd}.{sign(exp, rnd, ep)}", exp


def token_left(tok, ep):
    """Seconds left on a good token for this lockdown, else 0."""
    try:
        v, exp, rnd, sig = tok.split(".")
        if v != "v1" or not ep or not hmac.compare_digest(sig, sign(int(exp), rnd, ep)): return 0
        return max(0, int(exp) - int(time.time()))
    except Exception:
        return 0


def pass_ok(pw):
    try:
        kind, salt, want = open(os.path.join(SECRET_DIR, "pass")).read().strip().split("$")
        got = hashlib.scrypt(pw.encode(), salt=bytes.fromhex(salt), n=2 ** 15, r=8, p=1, dklen=32, maxmem=96 * 1024 * 1024).hex()
        return kind == "scrypt" and hmac.compare_digest(got, want)
    except Exception:
        return False


def page():
    js = open(SCREEN_JS).read()
    return ("<!doctype html><html lang=en><head><meta charset=utf-8><meta name=viewport content='width=device-width,initial-scale=1'>"
            "<meta name=robots content=noindex><title>Critical security error</title><style>html,body{margin:0;background:#0a0a0c}</style></head><body>"
            "<script>" + js + "\nHwlLock.show();</script></body></html>").encode()


ALLOW = {}   # ip -> (lockdown epoch, expiry): sites on another domain (the duckdns API host) can't see the cookie, so the unlocker's address is let through too


def ipkey(ip):
    return ip.rsplit(":", 4)[0] if ":" in ip else ip      # an IPv6 /64 is one home


def ip_ok(ip, ep):
    a = ALLOW.get(ipkey(ip))
    return bool(a and a[0] == ep and a[1] > time.time())


class H(http.server.BaseHTTPRequestHandler):
    server_version = "hwl-lock"

    def log_message(self, *a): pass

    def ip(self):
        xf = self.headers.get("X-Forwarded-For", "")
        return (xf.split(",")[-1].strip() or self.client_address[0])[:64]

    def out(self, code, body=b"", ctype="application/json", extra=None):
        self.send_response(code); self.send_header("Content-Type", ctype); self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store"); self.send_header("X-Robots-Tag", "noindex")
        o = self.headers.get("Origin", "")
        if ORIGIN.match(o):
            self.send_header("Access-Control-Allow-Origin", o); self.send_header("Vary", "Origin")
            self.send_header("Access-Control-Allow-Headers", "Authorization, X-Hwl-Token"); self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        for k, v in (extra or {}).items(): self.send_header(k, v)
        self.end_headers(); self.wfile.write(body)

    def j(self, code, obj, extra=None): self.out(code, json.dumps(obj).encode(), extra=extra)

    def cookie_tok(self):
        m = re.search(r"(?:^|;\s*)hwl_unlock=([^;]*)", self.headers.get("Cookie", ""))
        return m.group(1) if m else ""

    def do_OPTIONS(self): self.out(204)

    def sync(self):
        """One unlock for every site: the lock screen posts its token here (on the OTHER root domain), we set the cookie for
        that domain and send the browser back. Browsers never share a cookie between chausima.com and civilinitiatives.org."""
        from urllib.parse import parse_qs, urlparse
        try:
            n = int(self.headers.get("Content-Length") or 0)
            f = parse_qs(self.rfile.read(min(n, 2048)).decode())
            tok, nxt = f.get("t", [""])[0], f.get("next", [""])[0]
            u = urlparse(nxt)
        except Exception:
            return self.j(400, {"error": "Bad request."})
        left = token_left(tok, epoch())
        if not left or u.scheme != "https" or not ORIGIN.match("https://" + (u.hostname or "")):
            return self.j(403, {"error": "No."})
        host = (self.headers.get("X-Forwarded-Host") or self.headers.get("Host") or "").split(":")[0].lower()
        dom = next((r for r in ("chausima.com", "civilinitiatives.org") if host == r or host.endswith("." + r)), "")
        ck = f"hwl_unlock={tok}; Max-Age={left}; Path=/; " + (f"Domain={dom}; " if dom else "") + "Secure; SameSite=Lax"
        self.send_response(303); self.send_header("Location", nxt); self.send_header("Set-Cookie", ck)
        self.send_header("Cache-Control", "no-store"); self.send_header("Content-Length", "0"); self.end_headers()

    def do_GET(self):
        p = self.path.split("?")[0]; ep = epoch()
        if p.endswith("/state.json"):
            left = token_left(self.headers.get("X-Hwl-Token", ""), ep) if ep else 0
            return self.j(200, {"locked": bool(ep), "since": ep, "unlocked": left > 0, "left": left})
        if p.endswith("/check"):                                   # Caddy's forward_auth: 2xx = let the request through
            if not ep or token_left(self.cookie_tok(), ep) > 0 or ip_ok(self.ip(), ep):
                return self.out(204)
            acc = self.headers.get("Accept", "")
            if "text/html" in acc and self.headers.get("X-Forwarded-Method", "GET") in ("GET", "HEAD"):
                return self.out(503, page(), "text/html; charset=utf-8", {"Retry-After": "3600"})
            return self.j(503, {"error": "Critical security error. All systems are shut down.", "code": "HWL-SEC-LOCK"}, {"Retry-After": "3600"})
        if p.endswith("/health"): return self.j(200, {"ok": True})
        self.j(404, {"error": "Not found."})

    def do_POST(self):
        if self.path.split("?")[0].endswith("/sync"): return self.sync()
        if not self.path.split("?")[0].endswith("/unlock"): return self.j(404, {"error": "Not found."})
        ep, ip, now = epoch(), self.ip(), time.time()
        if not ep: return self.j(409, {"error": "Lockdown isn't on."})
        with GLOCK:
            fails[ip] = [t for t in fails.get(ip, []) if now - t < 600]
            if now < banned.get(ip, 0) or now < closed_until[0]: return self.j(429, {"error": "Too many tries."})
        a = self.headers.get("Authorization", "")
        pw = a[7:] if a.startswith("Bearer ") else ""
        if pw and len(pw) < 300 and pass_ok(pw):
            tok, exp = make_token(ep)
            ALLOW[ipkey(self.ip())] = (ep, time.time() + HOUR)
            with GLOCK: fails.pop(ip, None)
            return self.j(200, {"token": tok, "max": HOUR})
        with GLOCK:
            fails.setdefault(ip, []).append(now)
            if len(fails[ip]) >= 5: banned[ip] = now + HOUR
            allf = sum(len([t for t in v if now - t < HOUR]) for v in fails.values())
            if allf >= 30: closed_until[0] = now + HOUR
        time.sleep(1.0)
        self.j(403, {"error": "No."})


if __name__ == "__main__":
    http.server.ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
