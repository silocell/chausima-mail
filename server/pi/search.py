#!/usr/bin/env python3
"""π search for chausima.com/finder: the server looks through its own digits (made by hwl-pi) so phones don't have to
download them. Listens on 127.0.0.1 only; Caddy sends https://auth.chausima.com/pi/search?kind=dec|let&q=... here.
Answer: {"found": true, "pos": 13806, "count": 3, "scanned": 10000000, "start": ..., "window": "..."}
pos counts from 0 = the first digit after "3."  Standard library only (works on the server's own Python 3)."""
import json, mmap, os, re, sys, time
from http.server import BaseHTTPRequestHandler, HTTPServer
from socketserver import ThreadingMixIn
from urllib.parse import urlparse, parse_qs

PUB = sys.argv[1] if len(sys.argv) > 1 else "/mnt/launchpad-data/pi/public"
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 8097
WINDOW = 9000                       # digits sent back on each side, for the zoom
OK = {"dec": re.compile(r"^[0-9]{1,16}$"), "let": re.compile(r"^[A-Z]{1,12}$")}
_maps, _cache = {}, {}

def files(kind):
    out, n = [], 0
    while True:
        p = os.path.join(PUB, "%s-%03d.txt" % (kind, n))
        if not os.path.exists(p): return out
        out.append(p); n += 1

def view(path):
    st = os.stat(path); key = (path, st.st_mtime, st.st_size)
    if key not in _maps:
        with open(path, "rb") as f: _maps[key] = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
    return _maps[key]

def count_in(m, qb):
    c, i = 0, m.find(qb)
    while i >= 0:
        c += 1; i = m.find(qb, i + 1)
    return c

def search(kind, q):
    fs = files(kind)
    if not fs: return {"found": False, "error": "not ready", "scanned": 0}
    per = os.path.getsize(fs[0]); qb = q.encode(); count = 0; prev_tail = b""
    for n, path in enumerate(fs):
        m = view(path)
        # a match that starts at the end of the previous file and finishes in this one
        edge = prev_tail + m[:len(qb) - 1]; i = edge.find(qb)
        hit = (n * per - len(prev_tail) + i) if (prev_tail and i >= 0) else -1
        j = m.find(qb)
        if hit < 0 and j >= 0: hit = n * per + j
        count += count_in(m, qb) + (1 if prev_tail and i >= 0 else 0)
        if hit >= 0:
            return {"found": True, "pos": hit, "count": count, "scanned": n * per + len(m), "per": per, "files": len(fs)}
        prev_tail = m[-(len(qb) - 1):] if len(qb) > 1 else b""
    return {"found": False, "scanned": sum(os.path.getsize(p) for p in fs), "files": len(fs)}

def window(kind, pos, per):
    a, b, out = max(0, pos - WINDOW), pos + WINDOW, b""
    for n in range(a // per, b // per + 1):
        p = os.path.join(PUB, "%s-%03d.txt" % (kind, n))
        if not os.path.exists(p): break
        m = view(p); lo = max(a, n * per) - n * per; hi = min(b, (n + 1) * per) - n * per
        out += m[lo:hi]
    return a, out.decode("ascii")

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code); self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")   # Caddy adds Access-Control-Allow-Origin
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        u = urlparse(self.path); a = parse_qs(u.query)
        if u.path.rstrip("/") != "/search": return self.send(404, {"error": "not found"})
        kind = (a.get("kind") or ["dec"])[0]; q = (a.get("q") or [""])[0].strip().upper()
        if kind not in OK or not OK[kind].match(q): return self.send(400, {"error": "digits only (up to 16), or letters A-Z (up to 12)"})
        t = time.time(); key = (kind, q, len(files(kind)))
        r = _cache.get(key) or search(kind, q)
        if len(_cache) > 500: _cache.clear()
        _cache[key] = r
        r = dict(r)
        if r.get("found"): r["start"], r["window"] = window(kind, r["pos"], r["per"])
        r["ms"] = int((time.time() - t) * 1000)
        self.send(200, r)

class S(ThreadingMixIn, HTTPServer): daemon_threads = True

if __name__ == "__main__":
    S(("127.0.0.1", PORT), H).serve_forever()
