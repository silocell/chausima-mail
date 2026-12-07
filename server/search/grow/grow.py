#!/usr/bin/env python3
"""Chausima Search: add any website.

POST /search/v1/add {"url": "flipkart.com"}  ->  {"ok": true, "host": "flipkart.com", "status": "queued"}

Queues a crawl of that site (up to 300 pages, 3 links deep, robots.txt obeyed) in our own YaCy index, so it
shows up in Chausima Search within minutes to hours. Guarded so it can't be used against anyone:
  - public web addresses only: the name must resolve, and only to public internet addresses (no private,
    loopback, cloud-metadata or our own server's addresses), on the normal web ports
  - each site is queued at most once a week; 25 sites a day from one IP; 3000 a day in all
Listens on 127.0.0.1:8742; Caddy sends /search/v1/add here. The YaCy password comes from the environment.
"""
import ipaddress, json, os, re, socket, sqlite3, sys, time, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 8742
YACY = "http://127.0.0.1:8090"
PW = os.environ.get("YACY_ADMIN_PASS", "")
DB = os.path.join(os.environ.get("STATE_DIRECTORY", "/var/lib/hwl-search-grow"), "grow.db")
PER_IP_DAY, ALL_DAY, AGAIN_AFTER = 25, 3000, 7 * 86400
OURS = ("chausima.com", "civilinitiatives.org", "duckdns.org", "localhost")
HOST_RX = re.compile(r"^(?=.{4,253}$)([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+(?:[a-z]{2,24}|xn--[a-z0-9-]{2,59})$")


def db():
    c = sqlite3.connect(DB, timeout=10)
    c.execute("create table if not exists q (host text primary key, at integer, ip text)")
    c.execute("create table if not exists hits (day text, ip text, n integer, primary key (day, ip))")
    return c


def clean(raw):
    """A site's host name from what someone typed ("flipkart.com", "https://www.bbc.co.uk/news"), or None."""
    raw = (raw or "").strip()[:300]
    if not raw or " " in raw:
        return None
    if not re.match(r"^[a-z][a-z0-9+.-]*://", raw, re.I):
        raw = "https://" + raw
    try:
        u = urllib.parse.urlsplit(raw)
    except ValueError:
        return None
    if u.scheme.lower() not in ("http", "https") or u.username or u.password:
        return None
    if u.port not in (None, 80, 443):
        return None
    host = (u.hostname or "").lower().rstrip(".")
    try:
        host = host.encode("idna").decode("ascii")
    except UnicodeError:
        return None
    if not HOST_RX.match(host) or any(host == o or host.endswith("." + o) for o in OURS):
        return None
    return host


def public(host):
    """True when the name resolves, and only to public internet addresses."""
    try:
        infos = socket.getaddrinfo(host, 443, proto=socket.IPPROTO_TCP)
    except OSError:
        return False
    addrs = {i[4][0] for i in infos}
    if not addrs:
        return False
    for a in addrs:
        ip = ipaddress.ip_address(a.split("%")[0])
        if not ip.is_global or ip.is_multicast:
            return False
    return True


def queue(host):
    q = urllib.parse.urlencode({
        "crawlingstart": "1", "crawlingMode": "url", "crawlingURL": f"https://{host}/", "range": "domain",
        "crawlingDepth": "3", "crawlingDomMaxCheck": "on", "crawlingDomMaxPages": "300", "crawlingQ": "off",
        "indexText": "on", "indexMedia": "off", "storeHTCache": "off", "obeyHtmlRobotsNoindex": "on",
        "obeyHtmlRobotsNofollow": "on", "cachePolicy": "iffresh", "deleteold": "off",
        "mustnotmatch": r".*(login|signin|sign-in|register|account|basket|cart|checkout|/search|\?).*",
    })
    pm = urllib.request.HTTPPasswordMgrWithDefaultRealm()
    pm.add_password(None, YACY, "admin", PW)
    op = urllib.request.build_opener(urllib.request.HTTPDigestAuthHandler(pm))
    with op.open(f"{YACY}/Crawler_p.html?{q}", timeout=20) as r:
        return r.status == 200


class H(BaseHTTPRequestHandler):
    server_version = "chausima-grow"

    def _send(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass

    def do_POST(self):
        if self.path.split("?")[0] != "/search/v1/add":
            return self._send(404, {"ok": False, "error": "not found"})
        try:
            n = min(int(self.headers.get("content-length") or 0), 2000)
            body = json.loads(self.rfile.read(n) or b"{}")
        except (ValueError, json.JSONDecodeError):
            return self._send(400, {"ok": False, "error": "send JSON like {\"url\": \"example.com\"}"})
        host = clean(body.get("url") if isinstance(body, dict) else None)
        if not host:
            return self._send(400, {"ok": False, "error": "that isn't a website address"})
        ip = (self.headers.get("x-forwarded-for") or self.client_address[0]).split(",")[0].strip()
        day = time.strftime("%Y-%m-%d", time.gmtime())
        c = db()
        try:
            row = c.execute("select at from q where host=?", (host,)).fetchone()
            if row and time.time() - row[0] < AGAIN_AFTER:
                return self._send(200, {"ok": True, "host": host, "status": "already queued"})
            mine = c.execute("select n from hits where day=? and ip=?", (day, ip)).fetchone()
            total = c.execute("select coalesce(sum(n),0) from hits where day=?", (day,)).fetchone()[0]
            if (mine and mine[0] >= PER_IP_DAY) or total >= ALL_DAY:
                return self._send(429, {"ok": False, "error": "that's enough new sites for today - try again tomorrow"})
            if not public(host):
                return self._send(400, {"ok": False, "error": "that website can't be reached"})
            if not queue(host):
                return self._send(502, {"ok": False, "error": "the search index is busy - try again later"})
            c.execute("insert or replace into q values (?,?,?)", (host, int(time.time()), ip))
            c.execute("insert into hits values (?,?,1) on conflict(day, ip) do update set n=n+1", (day, ip))
            c.commit()
            return self._send(200, {"ok": True, "host": host, "status": "queued"})
        except Exception as e:  # noqa: BLE001 - one bad request mustn't stop the service
            print("grow:", type(e).__name__, e, file=sys.stderr)
            return self._send(500, {"ok": False, "error": "something went wrong"})
        finally:
            c.close()


if __name__ == "__main__":
    if not PW:
        sys.exit("YACY_ADMIN_PASS isn't set")
    os.makedirs(os.path.dirname(DB), exist_ok=True)
    db().close()
    ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
