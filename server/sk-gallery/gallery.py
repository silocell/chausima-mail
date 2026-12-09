#!/usr/bin/env python3
"""SK Gallery: where people post the games they make in SK Code, on our own server (HEH-Live).

Listens on 127.0.0.1:8745; Caddy sends https://auth.chausima.com/sk-gallery/... here.
  GET  /sk-gallery/api/health
  GET  /sk-gallery/api/list?sort=new|top|plays&q=<words>&page=<n>    public list (newest first by default)
  GET  /sk-gallery/api/game/<id>                                       one game
  GET  /sk-gallery/files/<id>.skc   (or .sb3)                          the project file, for SK Code's player
  GET  /sk-gallery/thumbs/<id>.png                                     its picture
  POST /sk-gallery/api/post?title=&desc=&by=&scratch=   body: the project (zip)    signed in (scratch: its Scratch link, optional)
  POST /sk-gallery/api/thumb/<id>                            body: a PNG (from the stage)  signed in, your game
  POST /sk-gallery/api/play/<id>                                       counts a play
  POST /sk-gallery/api/like/<id>                                       like / unlike      signed in
  POST /sk-gallery/api/report/<id>     {"reason": "..."}               signed in
  POST /sk-gallery/api/delete/<id>                                     your game, or an admin
  GET  /sk-gallery/api/mine                                            your games          signed in
  GET  /sk-gallery/api/reported                                        admins: hidden and reported games
  POST /sk-gallery/api/restore/<id>                                    admins: put a hidden game back

Rules, in order:
  - posting, liking and reporting need a Launchpad / Chausima ID sign-in (its signature is checked here);
  - games go public straight away; 3 reports from different people hide a game until an admin looks
    (a report from an admin hides it at once); admins see reports and can restore or delete;
  - files: a zip with project.json and only pictures and sounds, at most 10 MB packed and 60 MB unpacked
    (zip-bomb check), re-packed here at the tightest setting; anything else in the zip is dropped;
  - titles, descriptions and creator names: length limits, and no email addresses, phone numbers or
    street addresses (the same idea as hwchat's personal-info filter); creator names are letters, numbers
    and _ only;
  - 10 posts a day per person.
No AI is used, so posting costs nothing.
"""
import base64, hashlib, hmac, http.server, io, json, os, re, secrets, sqlite3, threading, time, urllib.parse, urllib.request, zipfile

PORT = int(os.environ.get("SKG_PORT", "8745"))
ROOT = os.environ.get("SKG_ROOT", "/srv/sk-gallery")
JWT_SECRET = os.environ.get("JWT_SECRET", "")
SERVICE_KEY = os.environ.get("SERVICE_ROLE_KEY", "")
GATEWAY = os.environ.get("SKG_SUPABASE", "http://127.0.0.1:8000")
OWNER = "shivkforindia@gmail.com"
MAX_ZIP = 10 * 1024 * 1024
MAX_UNZIPPED = 60 * 1024 * 1024
MAX_THUMB = 400 * 1024
PER_DAY = int(os.environ.get("SKG_PER_DAY", "10"))
HIDE_AFTER = 3
ASSET_OK = re.compile(r"^[0-9a-f]{32}\.(svg|png|jpg|jpeg|bmp|gif|wav|mp3|ogg)$")
PERSONAL = [re.compile(p, re.I) for p in (
    r"[\w.+-]+@[\w-]+\.[\w.]+",                                   # email
    r"(\+?\d[\d\s().-]{8,}\d)",                                    # phone-like
    r"\b\d{1,4}\s+\w+\s+(road|rd|street|st|avenue|ave|lane|ln|close|drive|dr|way|crescent|gardens)\b",  # street address
    r"\b[A-Z]{1,2}\d[A-Z\d]?\s*\d[A-Z]{2}\b")]                    # UK postcode
RUDE = re.compile(r"\b(fuck|shit|bitch|cunt|nigg|fag|retard|porn|sex)\w*", re.I)

lock = threading.RLock()
os.makedirs(os.path.join(ROOT, "files"), exist_ok=True)
os.makedirs(os.path.join(ROOT, "thumbs"), exist_ok=True)
db = sqlite3.connect(os.path.join(ROOT, "gallery.db"), check_same_thread=False)
db.row_factory = sqlite3.Row
db.executescript("""
create table if not exists games (id text primary key, owner text not null, by text not null, title text not null, descr text not null,
  type text not null, size integer not null, created integer not null, plays integer not null default 0, likes integer not null default 0,
  hidden integer not null default 0, thumb integer not null default 0);
create table if not exists likes (game text not null, who text not null, primary key (game, who));
create table if not exists reports (game text not null, who text not null, reason text not null, at integer not null, primary key (game, who));
create index if not exists games_created on games (created);
""")
if "scratch" not in [c[1] for c in db.execute("pragma table_info(games)")]:
    db.execute("alter table games add column scratch text not null default ''"); db.commit()


class Refused(Exception):
    def __init__(self, msg, code=400):
        super().__init__(msg); self.code = code


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


def b64d(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def who(auth):
    """(user id, email) behind a sign-in, or Refused. Signature, expiry and role are checked here."""
    tok = auth[7:].strip() if auth[:7].lower() == "bearer " else ""
    try:
        h, p, sig = tok.split(".")
        if json.loads(b64d(h)).get("alg") != "HS256" or not JWT_SECRET:
            raise ValueError
        good = hmac.new(JWT_SECRET.encode(), (h + "." + p).encode(), hashlib.sha256).digest()
        if not hmac.compare_digest(good, b64d(sig)):
            raise ValueError
        c = json.loads(b64d(p))
    except Exception:
        raise Refused("Sign in to post, like or report games.", 401)
    if c.get("exp", 0) < time.time() or c.get("role") != "authenticated" or not c.get("sub"):
        raise Refused("Your sign-in has expired. Sign in again.", 401)
    return str(c["sub"]), str(c.get("email") or "").lower()


_admins = {}


def is_admin(email):
    if email == OWNER:
        return True
    hit = _admins.get(email)
    if hit and time.time() - hit[1] < 600:
        return hit[0]
    yes = False
    if SERVICE_KEY and email:
        try:
            q = urllib.parse.quote(email)
            req = urllib.request.Request(f"{GATEWAY}/rest/v1/extra_admins?select=enabled&email=eq.{q}",
                                         headers={"apikey": SERVICE_KEY, "Authorization": "Bearer " + SERVICE_KEY})
            with urllib.request.urlopen(req, timeout=10) as r:
                yes = any(row.get("enabled") for row in json.load(r))
        except Exception as e:
            log("admin check", type(e).__name__)
    _admins[email] = (yes, time.time())
    return yes


def clean_text(s, field, most, least=0):
    s = re.sub(r"[\x00-\x08\x0b-\x1f\x7f]", "", str(s or "")).strip()
    if len(s) < least:
        raise Refused(f"The {field} is too short.")
    if len(s) > most:
        raise Refused(f"The {field} is too long (at most {most} letters).")
    for p in PERSONAL:
        if p.search(s):
            raise Refused(f"Please take personal details (emails, phone numbers, addresses) out of the {field}.")
    if RUDE.search(s):
        raise Refused(f"Please keep the {field} friendly.")
    return s


def repack(data):
    """Check a posted project and pack it again tightly. Returns (bytes, type)."""
    if len(data) > MAX_ZIP:
        raise Refused("That project is over 10 MB, even after shrinking. Try smaller sounds or pictures.", 413)
    try:
        z = zipfile.ZipFile(io.BytesIO(data))
        infos = z.infolist()
    except Exception:
        raise Refused("That isn't an SK Code or Scratch project file.")
    if sum(i.file_size for i in infos) > MAX_UNZIPPED or len(infos) > 3000:
        raise Refused("That project is too big once unpacked.", 413)
    names = {i.filename for i in infos}
    if "project.json" not in names:
        raise Refused("That isn't an SK Code or Scratch 3 project (no project.json inside).")
    try:
        project = json.loads(z.read("project.json"))
        assert isinstance(project.get("targets"), list) and project["targets"]
    except Exception:
        raise Refused("That project's inside is damaged.")
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as w:
        w.writestr("project.json", json.dumps(project, separators=(",", ":")))
        for n in sorted(names):
            if ASSET_OK.match(n):
                w.writestr(n, z.read(n))
    core = {"motion", "looks", "sound", "event", "control", "sensing", "operator", "data", "procedures", "argument",
            "pen", "music", "videoSensing", "text2speech", "translate", "makeymakey", "microbit", "ev3", "boost", "wedo2", "gdxfor"}
    used = {str(b.get("opcode", "")).split("_")[0] for t in project["targets"] for b in (t.get("blocks") or {}).values() if isinstance(b, dict)}
    return out.getvalue(), ("sb3" if used <= core else "skc")


def row(r, me=None):
    d = {k: r[k] for k in ("id", "by", "title", "type", "size", "created", "plays", "likes")}
    d["description"] = r["descr"]
    d["thumb"] = f"/sk-gallery/thumbs/{r['id']}.png" if r["thumb"] else ""
    d["file"] = f"/sk-gallery/files/{r['id']}.{r['type']}"
    d["scratch"] = r["scratch"]
    if me:
        d["mine"] = r["owner"] == me
        d["liked"] = bool(db.execute("select 1 from likes where game=? and who=?", (r["id"], me)).fetchone())
    return d


class H(http.server.BaseHTTPRequestHandler):
    server_version = "SKGallery"

    def log_message(self, *a):
        pass

    def send(self, code, body, ctype="application/json", cache=None):
        b = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("content-type", ctype)
        self.send_header("content-length", str(len(b)))
        self.send_header("x-content-type-options", "nosniff")
        if cache:
            self.send_header("cache-control", cache)
        self.end_headers()
        self.wfile.write(b)

    def body(self, most):
        n = int(self.headers.get("content-length") or 0)
        if n > most:
            raise Refused("That's too big.", 413)
        return self.rfile.read(n)

    def me(self, need=True):
        a = self.headers.get("Authorization", "")
        if not a and not need:
            return None, ""
        try:
            return who(a)
        except Refused:
            if need:
                raise
            return None, ""

    def do_GET(self):
        try:
            self.route_get()
        except Refused as e:
            self.send(e.code, {"error": str(e)})
        except Exception as e:
            log("GET error", type(e).__name__, e)
            self.send(500, {"error": "Something went wrong."})

    def do_POST(self):
        try:
            self.route_post()
        except Refused as e:
            self.send(e.code, {"error": str(e)})
        except Exception as e:
            log("POST error", type(e).__name__, e)
            self.send(500, {"error": "Something went wrong."})

    def route_get(self):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        p = u.path
        if p == "/sk-gallery/api/health":
            return self.send(200, {"ok": True, "games": db.execute("select count(*) from games where hidden=0").fetchone()[0]})
        m = re.fullmatch(r"/sk-gallery/files/([a-z0-9]{12})\.(skc|sb3)", p)
        if m:
            r = db.execute("select type, hidden from games where id=?", (m[1],)).fetchone()
            if not r or r["hidden"]:
                raise Refused("That game isn't here.", 404)
            with open(os.path.join(ROOT, "files", m[1] + ".zip"), "rb") as f:
                return self.send(200, f.read(), "application/zip", "public, max-age=600")
        m = re.fullmatch(r"/sk-gallery/thumbs/([a-z0-9]{12})\.png", p)
        if m:
            path = os.path.join(ROOT, "thumbs", m[1] + ".png")
            if not os.path.exists(path):
                raise Refused("No picture.", 404)
            with open(path, "rb") as f:
                return self.send(200, f.read(), "image/png", "public, max-age=3600")
        me, email = self.me(need=False)
        if p == "/sk-gallery/api/list":
            sort = {"top": "likes desc, created desc", "plays": "plays desc, created desc"}.get((q.get("sort") or ["new"])[0], "created desc")
            page = max(0, min(200, int((q.get("page") or ["0"])[0] or 0)))
            words = (q.get("q") or [""])[0].strip()[:60]
            where, args = "hidden=0", []
            if words:
                where += " and (title like ? or by like ? or descr like ?)"
                args += ["%" + words + "%"] * 3
            rows = db.execute(f"select * from games where {where} order by {sort} limit 24 offset ?", (*args, page * 24)).fetchall()
            return self.send(200, {"games": [row(r, me) for r in rows]})
        m = re.fullmatch(r"/sk-gallery/api/game/([a-z0-9]{12})", p)
        if m:
            r = db.execute("select * from games where id=?", (m[1],)).fetchone()
            if not r or (r["hidden"] and not (me and (r["owner"] == me or is_admin(email)))):
                raise Refused("That game isn't here (it may have been removed).", 404)
            return self.send(200, {"game": row(r, me)})
        if p == "/sk-gallery/api/mine":
            me, email = self.me()
            rows = db.execute("select * from games where owner=? order by created desc", (me,)).fetchall()
            return self.send(200, {"games": [dict(row(r, me), hidden=bool(r["hidden"])) for r in rows]})
        if p == "/sk-gallery/api/reported":
            me, email = self.me()
            if not is_admin(email):
                raise Refused("Admins only.", 403)
            rows = db.execute("select g.*, count(r.who) n, group_concat(r.reason, ' | ') why from games g join reports r on r.game=g.id "
                              "group by g.id order by g.hidden desc, n desc").fetchall()
            return self.send(200, {"games": [dict(row(r), hidden=bool(r["hidden"]), reports=r["n"], reasons=r["why"]) for r in rows]})
        raise Refused("Not found.", 404)

    def route_post(self):
        u = urllib.parse.urlparse(self.path)
        q = {k: v[0] for k, v in urllib.parse.parse_qs(u.query).items()}
        p = u.path
        m = re.fullmatch(r"/sk-gallery/api/play/([a-z0-9]{12})", p)
        if m:
            with lock:
                db.execute("update games set plays=plays+1 where id=?", (m[1],)); db.commit()
            return self.send(200, {"ok": True})
        me, email = self.me()
        if p == "/sk-gallery/api/post":
            title = clean_text(q.get("title"), "title", 60, 2)
            desc = clean_text(q.get("desc"), "description", 600)
            by = str(q.get("by") or "").strip()
            if not re.fullmatch(r"[A-Za-z0-9_]{3,20}", by):
                raise Refused("Your creator name needs 3 to 20 letters, numbers or _ (no spaces).")
            clean_text(by, "creator name", 20)
            scratch = str(q.get("scratch") or "").strip()
            if scratch and not re.fullmatch(r"https://scratch\.mit\.edu/projects/\d{1,12}/?", scratch):
                raise Refused("The Scratch link should look like https://scratch.mit.edu/projects/123456789")
            with lock:
                n = db.execute("select count(*) from games where owner=? and created>?", (me, int(time.time()) - 86400)).fetchone()[0]
                if n >= PER_DAY and not is_admin(email):
                    raise Refused(f"You've posted {PER_DAY} games today - try again tomorrow.", 429)
            data, typ = repack(self.body(MAX_ZIP + 1))
            gid = secrets.token_hex(6)
            with open(os.path.join(ROOT, "files", gid + ".zip"), "wb") as f:
                f.write(data)
            with lock:
                db.execute("insert into games (id, owner, by, title, descr, type, size, created, scratch) values (?,?,?,?,?,?,?,?,?)",
                           (gid, me, by, title, desc, typ, len(data), int(time.time()), scratch))
                db.commit()
            log("posted", gid, typ, len(data))
            return self.send(200, {"ok": True, "id": gid, "type": typ, "size": len(data)})
        m = re.fullmatch(r"/sk-gallery/api/(thumb|like|report|delete|restore)/([a-z0-9]{12})", p)
        if not m:
            raise Refused("Not found.", 404)
        act, gid = m[1], m[2]
        r = db.execute("select * from games where id=?", (gid,)).fetchone()
        if not r:
            raise Refused("That game isn't here.", 404)
        admin = is_admin(email)
        if act == "thumb":
            if r["owner"] != me:
                raise Refused("That's not your game.", 403)
            png = self.body(MAX_THUMB)
            if not png.startswith(b"\x89PNG\r\n\x1a\n"):
                raise Refused("The picture must be a PNG.")
            with open(os.path.join(ROOT, "thumbs", gid + ".png"), "wb") as f:
                f.write(png)
            with lock:
                db.execute("update games set thumb=1 where id=?", (gid,)); db.commit()
            return self.send(200, {"ok": True})
        if act == "like":
            with lock:
                if db.execute("select 1 from likes where game=? and who=?", (gid, me)).fetchone():
                    db.execute("delete from likes where game=? and who=?", (gid, me)); liked = False
                else:
                    db.execute("insert into likes values (?,?)", (gid, me)); liked = True
                n = db.execute("select count(*) from likes where game=?", (gid,)).fetchone()[0]
                db.execute("update games set likes=? where id=?", (n, gid)); db.commit()
            return self.send(200, {"ok": True, "liked": liked, "likes": n})
        if act == "report":
            try:
                reason = clean_text(json.loads(self.body(4096) or b"{}").get("reason"), "reason", 300)
            except Refused:
                reason = "(reason removed: it had personal details)"
            with lock:
                db.execute("insert or replace into reports values (?,?,?,?)", (gid, me, reason or "(no reason)", int(time.time())))
                n = db.execute("select count(*) from reports where game=?", (gid,)).fetchone()[0]
                if admin or n >= HIDE_AFTER:
                    db.execute("update games set hidden=1 where id=?", (gid,))
                db.commit()
            log("report", gid, n, "hidden" if (admin or n >= HIDE_AFTER) else "")
            return self.send(200, {"ok": True, "message": "Thanks - an admin will look at it."})
        if act == "delete":
            if r["owner"] != me and not admin:
                raise Refused("That's not your game.", 403)
            with lock:
                for sub, ext in (("files", ".zip"), ("thumbs", ".png")):
                    try:
                        os.remove(os.path.join(ROOT, sub, gid + ext))
                    except FileNotFoundError:
                        pass
                for t in ("likes", "reports"):
                    db.execute(f"delete from {t} where game=?", (gid,))
                db.execute("delete from games where id=?", (gid,)); db.commit()
            log("deleted", gid, "by admin" if r["owner"] != me else "by owner")
            return self.send(200, {"ok": True})
        if act == "restore":
            if not admin:
                raise Refused("Admins only.", 403)
            with lock:
                db.execute("update games set hidden=0 where id=?", (gid,))
                db.execute("delete from reports where game=?", (gid,)); db.commit()
            return self.send(200, {"ok": True})


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True


if __name__ == "__main__":
    if not JWT_SECRET:
        log("WARNING: no JWT_SECRET - nobody can sign in to post")
    log("SK Gallery on 127.0.0.1:%d, files in %s" % (PORT, ROOT))
    Server(("127.0.0.1", PORT), H).serve_forever()
