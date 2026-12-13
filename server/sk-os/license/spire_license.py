#!/usr/bin/env python3
"""Spire OS licence service (auth.chausima.com/spire/).

What it protects: the Spire OS *extras* (our own apps and tools), not the free operating system underneath (that is
Ubuntu and GPL software; everyone may copy it). How it works:
  * Signed in with a Chausima Account you make ONE licence key (SPIRE-XXXXX-XXXXX-XXXXX-XXXXX). It is shown once and
    kept only as a SHA-256 hash. Making a new one cancels the old one.
  * Each key works on up to 3 devices. A device is a salted hash of the computer's id (the id itself never leaves).
    A device that stays quiet for 90 days frees its place.
  * The extras bundle is downloaded per account, only for an active key on a registered device. Every download is
    stamped with a private mark (account + date, signed) in several files, so a leaked copy can be traced.
  * Shiv can switch a key off or trace a mark from the server: spire-license-admin.
Listens on 127.0.0.1:8742; Caddy sends https://auth.chausima.com/spire/api/* here. No passwords are seen or kept.
"""
import base64, hashlib, hmac, http.server, io, json, os, re, secrets, sqlite3, tarfile, threading, time, gzip

PORT = int(os.environ.get("SPIRE_PORT", "8742"))
DB = os.environ.get("SPIRE_DB", "/var/lib/spire-license/licence.db")
EXTRAS = os.environ.get("SPIRE_EXTRAS", "/var/lib/spire-license/extras.tar")      # the base bundle (an ordinary tar)
JWT_SECRET = os.environ.get("JWT_SECRET", "")
MARK_SECRET = os.environ.get("SPIRE_MARK_SECRET", "")
MAX_DEVICES = 3
QUIET_DAYS = 90
LOCK = threading.Lock()


class Refused(Exception):
    def __init__(self, msg, code=400):
        super().__init__(msg); self.code = code


def b64d(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def who(tok):
    try:
        h, p, sig = tok.split(".")
        if json.loads(b64d(h)).get("alg") != "HS256" or not JWT_SECRET:
            raise ValueError
        good = hmac.new(JWT_SECRET.encode(), (h + "." + p).encode(), hashlib.sha256).digest()
        if not hmac.compare_digest(good, b64d(sig)):
            raise ValueError
        c = json.loads(b64d(p))
    except Exception:
        raise Refused("Sign in again.", 401)
    if c.get("exp", 0) < time.time() or c.get("role") != "authenticated" or not c.get("sub"):
        raise Refused("Your sign-in has expired. Sign in again.", 401)
    return str(c["sub"]), str(c.get("email") or "").lower()


def db():
    con = sqlite3.connect(DB, timeout=10); con.row_factory = sqlite3.Row
    con.executescript("""
      create table if not exists licence(id integer primary key, owner text not null, email text, hash text unique not null,
        prefix text, made integer, revoked integer default 0, note text);
      create table if not exists device(id integer primary key, licence integer not null, dev text not null, name text,
        first integer, seen integer, unique(licence, dev));
      create table if not exists download(id integer primary key, licence integer, owner text, at integer, mark text);
    """)
    return con


def hashkey(k):
    return hashlib.sha256(("spire-licence|" + k.strip().upper()).encode()).hexdigest()


def newkey():
    a = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    return "SPIRE-" + "-".join("".join(secrets.choice(a) for _ in range(5)) for _ in range(4))


def mark_for(owner, when):
    body = f"{owner[:8]}.{int(when)}"
    tag = hmac.new(MARK_SECRET.encode(), body.encode(), hashlib.sha256).hexdigest()[:16]
    return f"{body}.{tag}"


def check_mark(m):
    try:
        o, t, tag = m.strip().split(".")
        return hmac.compare_digest(hmac.new(MARK_SECRET.encode(), f"{o}.{t}".encode(), hashlib.sha256).hexdigest()[:16], tag), o, int(t)
    except Exception:
        return False, "", 0


def active_licence(con, key):
    r = con.execute("select * from licence where hash=?", (hashkey(key),)).fetchone()
    if not r or r["revoked"]:
        raise Refused("That key isn't valid (or it was switched off). Check it at auth.chausima.com/spire/", 403)
    return r


def device_ok(con, lic, dev, name, register):
    now = int(time.time())
    con.execute("delete from device where licence=? and seen<?", (lic["id"], now - QUIET_DAYS * 86400))
    d = con.execute("select * from device where licence=? and dev=?", (lic["id"], dev)).fetchone()
    if d:
        con.execute("update device set seen=? where id=?", (now, d["id"])); return
    if not register:
        raise Refused("This computer isn't activated. Run: sudo spire-activate", 403)
    n = con.execute("select count(*) from device where licence=?", (lic["id"],)).fetchone()[0]
    if n >= MAX_DEVICES:
        raise Refused(f"This key is already on {MAX_DEVICES} computers. Remove one at auth.chausima.com/spire/ first.", 409)
    con.execute("insert into device(licence,dev,name,first,seen) values(?,?,?,?,?)", (lic["id"], dev, (name or "computer")[:40], now, now))


def stamped_bundle(owner, when):
    """The base extras tar with a private mark added in a file and in a trailing comment of every script."""
    mark = mark_for(owner, when)
    out = io.BytesIO()
    with tarfile.open(EXTRAS) as src, tarfile.open(fileobj=out, mode="w") as dst:
        for m in src:
            f = src.extractfile(m) if m.isfile() else None
            if f is not None and re.search(r"\.(sh|py)$", m.name):
                data = f.read() + f"\n# spire-mark:{mark}\n".encode(); m.size = len(data)
                dst.addfile(m, io.BytesIO(data))
            else:
                dst.addfile(m, f)
        for name in ("share/spire/.licence-mark", "lib/spire/.m"):
            ti = tarfile.TarInfo("spire-extras/" + name); b = (mark + "\n").encode(); ti.size = len(b); ti.mtime = int(when); ti.mode = 0o644
            dst.addfile(ti, io.BytesIO(b))
    return gzip.compress(out.getvalue(), 6), mark


class H(http.server.BaseHTTPRequestHandler):
    server_version = "spire-license"

    def log_message(self, *a):
        pass

    def send(self, code, obj=None, raw=None, ctype="application/json", extra=None):
        body = raw if raw is not None else json.dumps(obj).encode()
        self.send_response(code); self.send_header("Content-Type", ctype); self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for k, v in (extra or {}).items(): self.send_header(k, v)
        self.end_headers(); self.wfile.write(body)

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n > 4096: raise Refused("Too big.", 413)
        return json.loads(self.rfile.read(n) or b"{}")

    def bearer(self):
        a = self.headers.get("Authorization", "")
        if not a.startswith("Bearer "): raise Refused("Sign in first.", 401)
        return a[7:]

    def handle_any(self, method):
        p = self.path.split("?")[0].replace("/spire/api", "")
        try:
            with LOCK:
                con = db()
                try:
                    return self.route(con, method, p)
                finally:
                    con.commit(); con.close()
        except Refused as e:
            self.send(e.code, {"error": str(e)})
        except Exception:
            self.send(500, {"error": "Something went wrong."})

    def route(self, con, method, p):
        now = int(time.time())
        if p == "/health": return self.send(200, {"ok": True})
        if method == "GET" and p == "/v1/me":
            owner, email = who(self.bearer())
            r = con.execute("select * from licence where owner=? and revoked=0", (owner,)).fetchone()
            if not r: return self.send(200, {"key": None, "email": email})
            devs = [dict(id=d["id"], name=d["name"], first=d["first"], seen=d["seen"]) for d in con.execute("select * from device where licence=? order by first", (r["id"],))]
            return self.send(200, {"key": r["prefix"] + "…", "made": r["made"], "devices": devs, "max": MAX_DEVICES, "email": email})
        if method == "POST" and p == "/v1/key":                       # make (or replace) my key; shown once
            owner, email = who(self.bearer())
            con.execute("update licence set revoked=1, note='replaced' where owner=? and revoked=0", (owner,))
            k = newkey()
            con.execute("insert into licence(owner,email,hash,prefix,made) values(?,?,?,?,?)", (owner, email, hashkey(k), k[:12], now))
            return self.send(200, {"key": k, "max": MAX_DEVICES})
        m = re.match(r"^/v1/device/(\d+)/remove$", p)
        if method == "POST" and m:
            owner, _ = who(self.bearer())
            con.execute("delete from device where id=? and licence in (select id from licence where owner=? and revoked=0)", (int(m.group(1)), owner))
            return self.send(200, {"ok": True})
        if method == "POST" and p == "/v1/activate":                  # from the computer: key + salted device id
            b = self.body(); lic = active_licence(con, str(b.get("key", "")))
            dev = str(b.get("device", ""))
            if not re.fullmatch(r"[0-9a-f]{64}", dev): raise Refused("Bad device id.")
            device_ok(con, lic, dev, str(b.get("name", "")), True)
            return self.send(200, {"ok": True, "lease_days": 14, "email": lic["email"]})
        if method == "POST" and p == "/v1/refresh":                   # weekly check: still valid?
            b = self.body(); lic = active_licence(con, str(b.get("key", "")))
            device_ok(con, lic, str(b.get("device", "")), "", False)
            return self.send(200, {"ok": True, "lease_days": 14})
        if method == "POST" and p == "/v1/extras":                    # the stamped bundle
            b = self.body(); lic = active_licence(con, str(b.get("key", "")))
            device_ok(con, lic, str(b.get("device", "")), "", False)
            if not os.path.exists(EXTRAS): raise Refused("The extras aren't published yet.", 404)
            data, mark = stamped_bundle(lic["owner"], now)
            con.execute("insert into download(licence,owner,at,mark) values(?,?,?,?)", (lic["id"], lic["owner"], now, mark))
            return self.send(200, raw=data, ctype="application/gzip", extra={"X-Spire-SHA256": hashlib.sha256(data).hexdigest()})
        raise Refused("Not found.", 404)

    def do_GET(self): self.handle_any("GET")
    def do_POST(self): self.handle_any("POST")


if __name__ == "__main__":
    if not (JWT_SECRET and MARK_SECRET):
        print("warning: JWT_SECRET / SPIRE_MARK_SECRET missing")
    os.makedirs(os.path.dirname(DB), exist_ok=True)
    http.server.ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
