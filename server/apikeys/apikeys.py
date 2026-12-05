#!/usr/bin/env python3
"""HWL Systems API keys (auth.chausima.com/apikeys): one key to call HWL Systems services from your own code.

Anyone can make a key. Without signing in it's a "free" key: only the free services, a smaller daily limit.
Signed in with a Launchpad account it's a "Launchpad" key: every service, a bigger daily limit. Keys of priority
users (helpers, Verified pupils, testers) get a bigger limit still, and admins' keys are always unlimited. An admin code
(made by Shiv in HWL Admin, one use each) makes a key unlimited; Shiv can switch that off again there.

Services
  ai.chat     Launchpad AI                     Launchpad keys only. Goes through Launchpad AI itself (hwchat), as the
                                               key's owner: the same safety check, personal-info filter, per-person
                                               limits and AI budget as on the site. Chats show in their Launchpad AI.
  remix       Remix (build a site from an      Launchpad keys only. Through the Remix service as the key's owner, so
              idea or a web address)           its own goes-per-day, safeguard and link check still apply.
  linkcheck   HWL Browser safety check         Every key. Is this web address OK for school?
  search      HWL Search                       Launchpad keys only. Our own search index (YaCy), read-only searches of
                                               the local index; never its admin side. YaCy stays private and controlled.
  web         Read a web page                  Launchpad keys only. The page's title and text. Only ordinary public
                                               websites (no IP addresses, private addresses, odd ports or our own
                                               servers), the HWL Browser safety check must say OK first, 2 MB, 12 s.

Listens on 127.0.0.1:8741. Caddy sends https://auth.chausima.com/api/* here. /internal/* is only for the HWL Admin
agent on this computer (Caddy never sends it here, and it also needs the admin secret).

Keys are shown once and kept only as a SHA-256 hash. The service never sees anyone's password.
"""
import base64, hashlib, hmac, html, http.client, http.server, ipaddress, json, os, re, secrets, socket, sqlite3, ssl
import threading, time, urllib.error, urllib.parse, urllib.request

PORT = int(os.environ.get("HWLAPI_PORT", "8741"))
DB = os.environ.get("HWLAPI_DB", "/var/lib/hwl-api/api.db")
GATEWAY = os.environ.get("HWLAPI_SUPABASE", "http://127.0.0.1:8000")
REMIX = os.environ.get("HWLAPI_REMIX", "http://127.0.0.1:8721")
YACY = os.environ.get("HWLAPI_YACY", "http://127.0.0.1:8090")
WEB_TEST = os.environ.get("HWLAPI_WEB_TEST") == "1"     # tests only: allows 127.0.0.1 pages
ANON = os.environ.get("ANON_KEY", "")
JWT_SECRET = os.environ.get("JWT_SECRET", "")
ADMIN_SECRET = os.environ.get("HWLAPI_ADMIN_SECRET", "")
FREE_PER_DAY = int(os.environ.get("HWLAPI_FREE_PER_DAY", "1000"))
USER_PER_DAY = int(os.environ.get("HWLAPI_USER_PER_DAY", "25000"))
PRIORITY_PER_DAY = int(os.environ.get("HWLAPI_PRIORITY_PER_DAY", "100000"))   # helpers, Verified pupils, testers
SERVICE_KEY = os.environ.get("SERVICE_ROLE_KEY", "")   # only to ask the database who's an admin or priority (hwl_rank)
PER_MINUTE = int(os.environ.get("HWLAPI_PER_MINUTE", "120"))           # bursts, every key (unlimited: 5x)
FREE_KEYS_PER_IP = int(os.environ.get("HWLAPI_FREE_KEYS_PER_IP", "3"))  # free keys made per address per day
USER_KEYS_MAX = int(os.environ.get("HWLAPI_USER_KEYS_MAX", "10"))       # active keys per Launchpad account
CODE_DAYS = 7
# the built-in demo key ("demo"), for the test page on status.civilinitiatives.org/api: no account behind it, a small
# shared daily limit, and only services that don't act as anyone (search, web, safety check)
DEMO_PER_DAY = int(os.environ.get("HWLAPI_DEMO_PER_DAY", "500"))
DEMO_PER_IP = int(os.environ.get("HWLAPI_DEMO_PER_IP", "40"))
DEMO_SERVICES = {"linkcheck", "search", "web"}
DEMO = {"id": "demo", "hash": "", "prefix": "demo", "name": "Built-in demo key", "owner": None, "email": None, "created": 0,
        "last_used": None, "unlimited": 0, "unlimited_note": None, "revoked": 0, "ip": None, "demo": True}

SERVICES = {
    "ai.chat":   {"name": "Launchpad AI", "signed_in": True, "path": "POST /api/v1/ai/chat"},
    "remix":     {"name": "Remix", "signed_in": True, "path": "POST /api/v1/remix/start, GET /api/v1/remix/job/<id>, GET /api/v1/remix/me"},
    "linkcheck": {"name": "HWL Browser safety check", "signed_in": False, "path": "POST /api/v1/linkcheck"},
    "search":    {"name": "HWL Search", "signed_in": True, "path": "GET /api/v1/search?q=<words>&n=<1-20>&start=<0+>"},
    "web":       {"name": "Read a web page", "signed_in": True, "path": "POST /api/v1/web"},
}
OUR_IPS = {ip for ip in os.environ.get("HWLAPI_OWN_IPS", "140.238.91.12").split(",") if ip}
LOCAL_NAMES = re.compile(r"(^|\.)(localhost|local|internal|lan|home|corp|intranet|arpa|test|invalid)$|(^|\.)duckdns\.org$|(^|\.)oraclecloud\.com$|(^|\.)civilinitiatives\.org$|(^|\.)chausima\.com$|metadata", re.I)
WEB_MAX = 2 * 1024 * 1024

lock = threading.RLock()
minute = {}   # key id -> [window start, count]


class Refused(Exception):
    def __init__(self, msg, code=400):
        super().__init__(msg)
        self.code = code


def log(*a):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), *a, flush=True)


# ---------- storage ----------
def db():
    c = sqlite3.connect(DB, timeout=10, isolation_level=None)
    c.row_factory = sqlite3.Row
    return c


def setup():
    os.makedirs(os.path.dirname(DB), exist_ok=True)
    with lock:
        c = db()
        c.execute("pragma journal_mode=wal")
        c.executescript("""
        create table if not exists keys(id text primary key, hash text unique not null, prefix text not null, name text not null,
            owner text, email text, created integer not null, last_used integer, unlimited integer not null default 0,
            unlimited_note text, revoked integer not null default 0, ip text);
        create table if not exists usage(key_id text not null, day text not null, service text not null, n integer not null default 0,
            primary key(key_id, day, service));
        create table if not exists codes(hash text primary key, made integer not null, expires integer not null, note text,
            used_by text, used_at integer);
        create table if not exists made(ip text not null, day text not null, n integer not null default 0, primary key(ip, day));
        """)
        c.close()


def today():
    return time.strftime("%Y-%m-%d", time.gmtime())


def sha(s):
    return hashlib.sha256(s.encode()).hexdigest()


# ---------- Launchpad sign-ins ----------
def b64d(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def b64e(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def who(tok):
    """(user id, email) from a Launchpad sign-in; its signature, expiry and role are checked here."""
    try:
        h, p, sig = tok.split(".")
        if json.loads(b64d(h)).get("alg") != "HS256" or not JWT_SECRET:
            raise ValueError
        good = hmac.new(JWT_SECRET.encode(), (h + "." + p).encode(), hashlib.sha256).digest()
        if not hmac.compare_digest(good, b64d(sig)):
            raise ValueError
        c = json.loads(b64d(p))
    except Exception:
        raise Refused("Sign in again on auth.chausima.com.", 401)
    if c.get("exp", 0) < time.time() or c.get("role") != "authenticated" or not c.get("sub"):
        raise Refused("Your sign-in has expired. Sign in again.", 401)
    return str(c["sub"]), str(c.get("email") or "").lower()


def as_owner(key):
    """A five-minute sign-in for the key's owner, made here, used only to call our own services for them."""
    now = int(time.time())
    h = b64e(json.dumps({"alg": "HS256", "typ": "JWT"}).encode())
    p = b64e(json.dumps({"sub": key["owner"], "email": key["email"] or "", "role": "authenticated", "aud": "authenticated",
                         "iss": "hwl-api", "iat": now, "exp": now + 300, "amr": [{"method": "api_key", "timestamp": now}]}).encode())
    s = b64e(hmac.new(JWT_SECRET.encode(), (h + "." + p).encode(), hashlib.sha256).digest())
    return h + "." + p + "." + s


# ---------- keys ----------
def new_key(name, owner, email, ip):
    name = re.sub(r"[\x00-\x1f]", "", str(name or "")).strip()[:60] or "My key"
    with lock:
        c = db()
        if owner:
            n = c.execute("select count(*) from keys where owner=? and revoked=0", (owner,)).fetchone()[0]
            if n >= USER_KEYS_MAX:
                raise Refused("You already have %d keys. Delete one first." % USER_KEYS_MAX, 429)
        else:
            row = c.execute("select n from made where ip=? and day=?", (ip, today())).fetchone()
            if row and row[0] >= FREE_KEYS_PER_IP:
                raise Refused("That's enough free keys for today. Sign in for a Launchpad key instead.", 429)
            c.execute("insert into made(ip, day, n) values(?,?,1) on conflict(ip, day) do update set n=n+1", (ip, today()))
        key = "hwl_" + secrets.token_urlsafe(30)
        kid = secrets.token_hex(6)
        c.execute("insert into keys(id, hash, prefix, name, owner, email, created, ip) values(?,?,?,?,?,?,?,?)",
                  (kid, sha(key), key[:10], name, owner, email or None, int(time.time()), ip))
        c.close()
    return key, kid


def find_key(key):
    if not key.startswith("hwl_") or len(key) > 100:
        raise Refused("That API key isn't right.", 401)
    with lock:
        c = db()
        k = c.execute("select * from keys where hash=?", (sha(key),)).fetchone()
        c.close()
    if not k or k["revoked"]:
        raise Refused("That API key isn't right, or it was deleted.", 401)
    return dict(k)


_ranks = {}


def rank(owner):
    """'admin', 'priority' or 'normal' for a Launchpad account (the database's hwl_rank, remembered 10 minutes)."""
    if not owner:
        return "normal"
    hit = _ranks.get(owner)
    if hit and time.time() - hit[1] < 600:
        return hit[0]
    r = "normal"
    if SERVICE_KEY:
        try:
            st, ct, raw = post_json(GATEWAY + "/rest/v1/rpc/hwl_rank", {"u": owner}, {"apikey": SERVICE_KEY, "Authorization": "Bearer " + SERVICE_KEY}, timeout=8)
            v = json.loads(raw or b"null") if st == 200 else None
            r = v if v in ("admin", "priority", "normal") else (hit[0] if hit else "normal")
        except Exception as e:
            log("rank", type(e).__name__)
            r = hit[0] if hit else "normal"
    _ranks[owner] = (r, time.time())
    return r


def tier(k):
    if k.get("demo"):
        return "demo"
    rk = rank(k["owner"])
    if rk == "admin":
        return "admin"
    if k["unlimited"]:
        return "unlimited"
    return "priority" if rk == "priority" else ("launchpad" if k["owner"] else "free")


def day_limit(k):
    t = tier(k)
    return None if t in ("admin", "unlimited") else {"demo": DEMO_PER_DAY, "priority": PRIORITY_PER_DAY, "launchpad": USER_PER_DAY, "free": FREE_PER_DAY}[t]


def used(c, kid, day=None):
    return c.execute("select coalesce(sum(n), 0) from usage where key_id=? and day=?", (kid, day or today())).fetchone()[0]


def spend(k, service, ip=""):
    """Count one call, or refuse it (signed-in only, daily limit, bursts)."""
    s = SERVICES[service]
    if k.get("demo"):
        if service not in DEMO_SERVICES:
            raise Refused(s["name"] + " needs your own key: make one at auth.chausima.com/apikeys.", 403)
        with lock:
            c = db()
            mine = c.execute("select coalesce(sum(n),0) from usage where key_id=? and day=?", ("demo:" + ip, today())).fetchone()[0]
            if mine >= DEMO_PER_IP:
                c.close()
                raise Refused("That's all the demo tries for today. Make your own free key at auth.chausima.com/apikeys.", 429)
            c.execute("insert into usage(key_id, day, service, n) values(?,?,?,1) on conflict(key_id, day, service) do update set n=n+1",
                      ("demo:" + ip, today(), service))
            c.close()
    elif s["signed_in"] and not k["owner"]:
        raise Refused(s["name"] + " needs a Launchpad key: sign in on auth.chausima.com/apikeys and make one there.", 403)
    now = time.time()
    t, lim = tier(k), day_limit(k)      # asks the database (outside the lock) at most every 10 minutes
    with lock:
        w = minute.get(k["id"])
        if not w or now - w[0] >= 60:
            w = minute[k["id"]] = [now, 0]
        w[1] += 1
        if w[1] > PER_MINUTE * {"admin": 5, "unlimited": 5, "priority": 2}.get(t, 1):
            raise Refused("Slow down: that's a lot of calls in one minute.", 429)
        c = db()
        if lim is not None and used(c, k["id"]) >= lim:
            c.close()
            raise Refused("This key has used its %s calls for today. It starts again at midnight (UK winter time)." % format(lim, ","), 429)
        c.execute("insert into usage(key_id, day, service, n) values(?,?,?,1) on conflict(key_id, day, service) do update set n=n+1",
                  (k["id"], today(), service))
        if not k.get("demo"):
            c.execute("update keys set last_used=? where id=?", (int(now), k["id"]))
        c.close()


def key_info(c, k, with_email=False):
    out = {"id": k["id"], "name": k["name"], "starts": k["prefix"] + "…", "tier": tier(k), "made": k["created"],
           "last_used": k["last_used"], "today": used(c, k["id"]), "limit": day_limit(k)}
    if with_email:
        out.update(email=k["email"], unlimited_note=k["unlimited_note"])
    return out


# ---------- admin codes (made in HWL Admin) ----------
ALPHA = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"


def new_code(note):
    raw = "".join(secrets.choice(ALPHA) for _ in range(12))
    code = "HWL-%s-%s-%s" % (raw[:4], raw[4:8], raw[8:])
    with lock:
        c = db()
        c.execute("insert into codes(hash, made, expires, note) values(?,?,?,?)",
                  (sha(code), int(time.time()), int(time.time()) + CODE_DAYS * 86400, str(note or "")[:80] or None))
        c.close()
    return code


def redeem(k, code):
    code = re.sub(r"[^A-Z0-9]", "", str(code or "").upper())
    if len(code) == 15 and code.startswith("HWL"):
        code = "HWL-%s-%s-%s" % (code[3:7], code[7:11], code[11:])
    with lock:
        c = db()
        row = c.execute("select * from codes where hash=?", (sha(code),)).fetchone()
        if not row or row["used_by"] or row["expires"] < time.time():
            c.close()
            time.sleep(1)
            raise Refused("That admin code isn't right, was already used, or has run out.", 403)
        c.execute("update codes set used_by=?, used_at=? where hash=?", (k["id"], int(time.time()), row["hash"]))
        c.execute("update keys set unlimited=1, unlimited_note=? where id=?", (row["note"] or "admin code", k["id"]))
        c.close()


# ---------- the services ----------
def post_json(url, body, headers, timeout=60):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), method="POST", headers={"content-type": "application/json", **headers})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, r.headers.get("content-type", ""), r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.headers.get("content-type", ""), e.read()


def ai_chat(k, body):
    text = str(body.get("message") or body.get("text") or "").strip()
    if not text:
        raise Refused("Send {\"message\": \"...\"}.")
    send = {"action": "send", "text": text[:20000]}
    if isinstance(body.get("thread"), str):
        send["thread"] = body["thread"]
    if isinstance(body.get("model"), str):
        send["model"] = body["model"][:80]
    tok = as_owner(k)
    st, ct, raw = post_json(GATEWAY + "/functions/v1/hwchat", send, {"apikey": ANON, "Authorization": "Bearer " + tok}, timeout=180)
    if "event-stream" in ct:
        parts, last, thread = [], {}, None
        for line in raw.decode("utf-8", "replace").splitlines():
            if not line.startswith("data: "):
                continue
            try:
                o = json.loads(line[6:])
            except ValueError:
                continue
            if "t" in o:
                parts.append(str(o["t"]))
            if o.get("thread"):
                thread = o["thread"]
            if o.get("done"):
                last = o
        if last.get("error"):
            raise Refused(str(last["error"]), int(last.get("status") or 502))
        return {"reply": last.get("reply") or "".join(parts), "thread": last.get("thread") or thread, "by": last.get("by")}
    try:
        j = json.loads(raw or b"{}")
    except ValueError:
        raise Refused("Launchpad AI isn't answering right now.", 502)
    if st >= 400 or j.get("error"):
        e = j.get("error")
        raise Refused(str(e.get("message") if isinstance(e, dict) else e or "Launchpad AI couldn't answer."), st if st >= 400 else 400)
    return {"reply": j.get("reply"), "thread": j.get("thread"), "by": j.get("by"), "blocked": bool(j.get("blocked"))}


def remix(k, method, sub, body):
    if not re.fullmatch(r"start|me|job/[A-Za-z0-9_-]{1,40}", sub or ""):
        raise Refused("Unknown Remix call.", 404)
    if (sub == "start") != (method == "POST"):
        raise Refused("Use POST for start and GET for the others.", 405)
    h = {"Authorization": "Bearer " + as_owner(k)}
    if method == "POST":
        b = {x: body[x] for x in ("mode", "url", "request", "kind") if isinstance(body.get(x), str)}
        if b.get("mode") not in ("site", "make"):
            raise Refused("mode must be \"site\" (with a url) or \"make\". Looking inside files is only on the Remix page.")
        st, ct, raw = post_json(REMIX + "/remix/api/start", b, h)
    else:
        req = urllib.request.Request(REMIX + "/remix/api/" + sub, headers=h)
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                st, raw = r.status, r.read()
        except urllib.error.HTTPError as e:
            st, raw = e.code, e.read()
    try:
        j = json.loads(raw or b"{}")
    except ValueError:
        raise Refused("Remix isn't answering right now.", 502)
    if st >= 400:
        raise Refused(str(j.get("error") or "Remix said no."), st)
    return j


def linkcheck(k, body):
    url = str(body.get("url") or "").strip()[:2000]
    if not url:
        raise Refused("Send {\"url\": \"https://...\"}.")
    if k["owner"]:
        h = {"apikey": ANON, "Authorization": "Bearer " + as_owner(k)}
    else:
        h = {"apikey": ANON, "Authorization": "Bearer " + ANON, "x-hwl-app": "hwl-browser-api"}
    st, ct, raw = post_json(GATEWAY + "/functions/v1/linkcheck", {"url": url}, h, timeout=40)
    try:
        j = json.loads(raw or b"{}")
    except ValueError:
        raise Refused("The safety check isn't answering right now.", 502)
    return {"ok": bool(j.get("ok")), "reason": j.get("reason")}


def search(q, n, start):
    q = re.sub(r"[\x00-\x1f]", " ", str(q or "")).strip()[:200]
    if not q:
        raise Refused("Send ?q=<words to search for>.")
    try:
        n = max(1, min(20, int(n or 10))); start = max(0, min(500, int(start or 0)))
    except ValueError:
        raise Refused("n and start must be numbers.")
    url = YACY + "/yacysearch.json?" + urllib.parse.urlencode({"query": q, "resource": "local", "maximumRecords": n, "startRecord": start, "contentdom": "text"})
    try:
        with urllib.request.urlopen(url, timeout=15) as r:
            j = json.load(r)
    except Exception:
        raise Refused("HWL Search isn't answering right now. Try again in a minute.", 503)
    ch = ((j.get("channels") or [{}])[0]) or {}
    clean = lambda t: html.unescape(re.sub(r"<[^>]+>", "", str(t or ""))).strip()
    items = [{"title": clean(i.get("title")), "url": i.get("link"), "snippet": clean(i.get("description"))[:400]}
             for i in (ch.get("items") or []) if str(i.get("link", "")).startswith(("http://", "https://"))]
    try:
        total = int(ch.get("totalResults") or 0)
    except ValueError:
        total = len(items)
    return {"query": q, "total": total, "start": start, "results": items}


def _public(host, port):
    """Every address the name points to must be an ordinary public one (not ours, not private)."""
    try:
        infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    except socket.gaierror:
        raise Refused("That website can't be found.", 400)
    ips = sorted({i[4][0] for i in infos})
    for ip in ips:
        a = ipaddress.ip_address(ip)
        if WEB_TEST and a.is_loopback:
            continue
        if not a.is_global or ip in OUR_IPS or a.is_multicast:
            raise Refused("That address can't be read from here.", 403)
    return ips[0]


def _safe_url(u):
    try:
        x = urllib.parse.urlsplit(str(u or "").strip())
    except ValueError:
        x = None
    if not x or x.scheme not in ("http", "https") or not x.hostname or x.username or x.password:
        raise Refused("Send a normal web address starting with https://.")
    host = x.hostname.lower().rstrip(".")
    port = x.port or (443 if x.scheme == "https" else 80)
    if not WEB_TEST and (port not in (80, 443) or LOCAL_NAMES.search(host)):
        raise Refused("That address can't be read from here.", 403)
    try:
        ipaddress.ip_address(host)
        if not WEB_TEST:
            raise Refused("Use the website's name, not an IP address.", 403)
    except ValueError:
        pass
    return x, host, port


class _Text(__import__("html.parser").parser.HTMLParser):
    SKIP = {"script", "style", "noscript", "svg", "template", "iframe", "head"}
    BLOCK = {"p", "div", "br", "li", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "section", "article", "header", "footer", "pre", "blockquote"}

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.out, self.skip, self.title, self.in_title, self.desc = [], 0, "", False, ""

    def handle_starttag(self, tag, attrs):
        if tag == "title":
            self.in_title = True
        elif tag == "meta":
            a = dict(attrs)
            if (a.get("name") or "").lower() == "description" and not self.desc:
                self.desc = (a.get("content") or "").strip()[:400]
        if tag in self.SKIP and tag != "head":
            self.skip += 1
        if tag in self.BLOCK:
            self.out.append("\n")

    def handle_endtag(self, tag):
        if tag == "title":
            self.in_title = False
        if tag in self.SKIP and tag != "head" and self.skip:
            self.skip -= 1
        if tag in self.BLOCK:
            self.out.append("\n")

    def handle_data(self, d):
        if self.in_title:
            self.title += d
        elif not self.skip:
            self.out.append(d)


def web(k, body):
    url = str(body.get("url") or "").strip()[:2000]
    _safe_url(url)                      # refuse odd addresses before using up a safety check
    linkcheck_ok = linkcheck(k, {"url": url}) if not WEB_TEST else {"ok": True}
    if not linkcheck_ok.get("ok"):
        raise Refused(linkcheck_ok.get("reason") or "That website can't be used here.", 403)
    for hop in range(4):
        x, host, port = _safe_url(url)
        ip = _public(host, port)
        path = (x.path or "/") + ("?" + x.query if x.query else "")
        # connect to the address that was checked, and (https) check the certificate for the website's name
        try:
            sock = socket.create_connection((ip, port), timeout=12)
            if x.scheme == "https":
                sock = ssl.create_default_context().wrap_socket(sock, server_hostname=host)
        except (OSError, ssl.SSLError):
            raise Refused("Couldn't connect to that website.", 502)
        conn = http.client.HTTPConnection(host, port, timeout=12)
        conn.sock = sock
        try:
            conn.request("GET", path, headers={"Host": host if port in (80, 443) else "%s:%d" % (host, port), "User-Agent": "HWL-Systems-API/1 (+https://auth.chausima.com/apikeys/)",
                                               "Accept": "text/html,text/plain;q=0.9,*/*;q=0.1", "Accept-Language": "en-GB,en;q=0.8"})
            r = conn.getresponse()
            if r.status in (301, 302, 303, 307, 308) and r.getheader("location"):
                url = urllib.parse.urljoin(url, r.getheader("location"))
                if not WEB_TEST:
                    v = linkcheck(k, {"url": url})
                    if not v.get("ok"):
                        raise Refused(v.get("reason") or "That website leads somewhere that can't be used here.", 403)
                continue
            ct = (r.getheader("content-type") or "").lower()
            if r.status >= 400:
                raise Refused("The website answered %d." % r.status, 502)
            if not ("html" in ct or ct.startswith("text/")):
                raise Refused("That address isn't a web page (it's %s)." % (ct.split(";")[0] or "something else"), 415)
            raw = r.read(WEB_MAX + 1)[:WEB_MAX]
        except (OSError, http.client.HTTPException, ssl.SSLError):
            raise Refused("Couldn't read that website.", 502)
        finally:
            conn.close()
        cs = re.search(r"charset=([\w-]+)", ct)
        try:
            text = raw.decode(cs.group(1) if cs else "utf-8", "replace")
        except LookupError:
            text = raw.decode("utf-8", "replace")
        if "html" in ct:
            p = _Text()
            try:
                p.feed(text); p.close()
            except Exception:
                pass
            title, desc, body_text = p.title.strip(), p.desc, "".join(p.out)
        else:
            title, desc, body_text = "", "", text
        body_text = re.sub(r"[ \t\r\f\v]+", " ", body_text)
        body_text = re.sub(r"\n\s*\n+", "\n\n", body_text).strip()
        return {"url": url, "title": re.sub(r"\s+", " ", title)[:300], "description": desc, "text": body_text[:20000], "cut": len(body_text) > 20000}
    raise Refused("That website sends you round too many times.", 502)


def guide():
    return {"name": "HWL Systems API", "keys": "https://auth.chausima.com/apikeys/",
            "how": "Send your key as 'Authorization: Bearer hwl_...' (or 'X-Api-Key: hwl_...').",
            "limits": {"free": FREE_PER_DAY, "launchpad": USER_PER_DAY, "priority": PRIORITY_PER_DAY, "admin": None, "unlimited": None, "per_minute": PER_MINUTE},
            "services": [{"id": s, "name": v["name"], "needs_launchpad_key": v["signed_in"], "call": v["path"]} for s, v in SERVICES.items()]}


# ---------- HTTP ----------
class Api(http.server.BaseHTTPRequestHandler):
    server_version = "hwl-api"

    def log_message(self, *a):
        pass

    def ip(self):
        return (self.headers.get("X-Forwarded-For") or "").split(",")[0].strip() or self.client_address[0]

    def reply(self, code, obj):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("cache-control", "no-store")
        self.send_header("access-control-allow-origin", "*")
        self.send_header("content-length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header("access-control-allow-origin", "*")
        self.send_header("access-control-allow-headers", "authorization, x-api-key, content-type")
        self.send_header("access-control-allow-methods", "GET, POST, OPTIONS")
        self.send_header("access-control-max-age", "86400")
        self.end_headers()

    def body(self):
        n = int(self.headers.get("content-length") or 0)
        if n > 1024 * 1024:
            raise Refused("Too big.", 413)
        if not n:
            return {}
        try:
            b = json.loads(self.rfile.read(n))
        except ValueError:
            raise Refused("Send JSON.")
        return b if isinstance(b, dict) else {}

    def bearer(self):
        a = self.headers.get("Authorization", "")
        return a[7:].strip() if a[:7].lower() == "bearer " else ""

    def api_key(self):
        k = (self.headers.get("X-Api-Key") or "").strip() or self.bearer()
        if k == "demo":
            return dict(DEMO)
        if not k.startswith("hwl_"):
            raise Refused("Send your API key: 'Authorization: Bearer hwl_...'. Make one at auth.chausima.com/apikeys.", 401)
        return find_key(k)

    def signed_in(self, required=True):
        t = self.bearer()
        if not t or t.startswith("hwl_"):
            if required:
                raise Refused("Sign in first.", 401)
            return None, None
        return who(t)

    def do_GET(self):
        self.handle_any("GET")

    def do_POST(self):
        self.handle_any("POST")

    def handle_any(self, method):
        try:
            path = urllib.parse.urlsplit(self.path).path.rstrip("/") or "/"
            if path.startswith("/internal/"):
                return self.reply(200, self.internal(method, path[10:]))
            if not path.startswith("/api"):
                raise Refused("Not found.", 404)
            p = path[4:] or "/"
            if p in ("/", "/v1") and method == "GET":
                return self.reply(200, guide())
            if p == "/health":
                return self.reply(200, {"ok": True})
            # managing keys (on the keys page)
            if p == "/keys" and method == "POST":
                owner, email = self.signed_in(required=False)
                key, kid = new_key(self.body().get("name"), owner, email, self.ip())
                c = db(); k = c.execute("select * from keys where id=?", (kid,)).fetchone(); info = key_info(c, k); c.close()
                return self.reply(200, {"key": key, **info, "note": "Copy it now: it won't be shown again."})
            if p == "/keys" and method == "GET":
                owner, _ = self.signed_in()
                c = db()
                rows = [key_info(c, r) for r in c.execute("select * from keys where owner=? and revoked=0 order by created desc", (owner,))]
                c.close()
                return self.reply(200, {"keys": rows})
            m = re.fullmatch(r"/keys/([0-9a-f]{12})/delete", p)
            if m and method == "POST":
                owner, _ = self.signed_in()
                with lock:
                    c = db(); n = c.execute("update keys set revoked=1 where id=? and owner=?", (m.group(1), owner)).rowcount; c.close()
                if not n:
                    raise Refused("That key isn't yours.", 404)
                return self.reply(200, {"deleted": m.group(1)})
            # with an API key
            if not p.startswith("/v1/"):
                raise Refused("Not found.", 404)
            k = self.api_key()
            s = p[4:]
            if s == "me":
                c = db()
                per = {r["service"]: r["n"] for r in c.execute("select service, n from usage where key_id=? and day=?", (k["id"], today()))}
                if k.get("demo"):
                    per = {r["service"]: r["n"] for r in c.execute("select service, n from usage where key_id=? and day=?", ("demo:" + self.ip(), today()))}
                out = {**key_info(c, k), "by_service": per,
                       "services": sorted(DEMO_SERVICES) if k.get("demo") else [x for x, v in SERVICES.items() if k["owner"] or not v["signed_in"]]}
                if k.get("demo"):
                    out.update(today=sum(per.values()), limit=DEMO_PER_IP)
                c.close()
                return self.reply(200, out)
            if k.get("demo") and s.startswith("key/"):
                raise Refused("The demo key can't be changed.", 403)
            if s == "key/delete" and method == "POST":
                with lock:
                    c = db(); c.execute("update keys set revoked=1 where id=?", (k["id"],)); c.close()
                return self.reply(200, {"deleted": k["id"]})
            if s == "key/redeem" and method == "POST":
                redeem(k, self.body().get("code"))
                return self.reply(200, {"tier": "unlimited"})
            if s == "ai/chat" and method == "POST":
                b = self.body(); spend(k, "ai.chat", self.ip())
                return self.reply(200, ai_chat(k, b))
            if s.startswith("remix/"):
                b = self.body() if method == "POST" else {}
                spend(k, "remix", self.ip())
                return self.reply(200, remix(k, method, s[6:], b))
            if s == "search" and method == "GET":
                spend(k, "search", self.ip())
                qs = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
                g = lambda x: (qs.get(x) or [""])[0]
                return self.reply(200, search(g("q"), g("n"), g("start")))
            if s == "web" and method == "POST":
                b = self.body(); spend(k, "web", self.ip())
                return self.reply(200, web(k, b))
            if s == "linkcheck" and method == "POST":
                b = self.body(); spend(k, "linkcheck", self.ip())
                return self.reply(200, linkcheck(k, b))
            raise Refused("Not found. See https://auth.chausima.com/api/ for the list.", 404)
        except Refused as e:
            self.reply(e.code, {"error": str(e)})
        except Exception as e:
            log("error", type(e).__name__, e)
            self.reply(500, {"error": "Something went wrong on our side."})

    # ---- HWL Admin (agent on this computer only) ----
    def internal(self, method, what):
        if not ADMIN_SECRET or not hmac.compare_digest(self.headers.get("X-Admin-Secret", ""), ADMIN_SECRET) or self.client_address[0] != "127.0.0.1":
            raise Refused("Not found.", 404)
        b = self.body() if method == "POST" else {}
        c = db()
        try:
            if what == "code":
                return {"code": new_code(b.get("note")), "days": CODE_DAYS}
            if what == "summary":
                d = today()
                return {"keys": c.execute("select count(*) from keys where revoked=0").fetchone()[0],
                        "free": c.execute("select count(*) from keys where revoked=0 and owner is null").fetchone()[0],
                        "calls_today": c.execute("select coalesce(sum(n),0) from usage where day=?", (d,)).fetchone()[0],
                        "codes_waiting": c.execute("select count(*) from codes where used_by is null and expires>?", (int(time.time()),)).fetchone()[0],
                        "unlimited": [key_info(c, r, True) for r in c.execute("select * from keys where revoked=0 and unlimited=1 order by created desc")],
                        "busiest": [key_info(c, r, True) for r in c.execute(
                            "select k.* from keys k join (select key_id, sum(n) t from usage where day=? group by key_id) u on u.key_id=k.id "
                            "where k.revoked=0 order by u.t desc limit 20", (d,))]}
            if what in ("limit", "delete"):
                kid = str(b.get("id") or "")
                with lock:
                    n = c.execute("update keys set unlimited=0, unlimited_note=null where id=?" if what == "limit"
                                  else "update keys set revoked=1 where id=?", (kid,)).rowcount
                if not n:
                    raise Refused("No such key.", 404)
                return {"ok": True, "id": kid}
            raise Refused("Not found.", 404)
        finally:
            c.close()


def main():
    setup()
    if not (JWT_SECRET and ANON):
        log("warning: JWT_SECRET / ANON_KEY missing - signed-in keys and the services won't work")
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Api)
    srv.daemon_threads = True
    log("HWL API on 127.0.0.1:%d (free %d/day, Launchpad %d/day)" % (PORT, FREE_PER_DAY, USER_PER_DAY))
    srv.serve_forever()


if __name__ == "__main__":
    main()
