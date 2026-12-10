#!/usr/bin/env python3
"""CTube search: searches all of YouTube for chausima.com/ctube with the official YouTube Data API v3.

Listens on 127.0.0.1:8746; Caddy sends https://auth.chausima.com/ctube-api/... here.
The API key stays on the server (/etc/ctube/env, set with `sudo /usr/local/sbin/ctube-key`), never in the page.
Answers are cached so the daily quota (10,000 units; a search costs 100) goes a long way.
  GET /ctube-api/health
  GET /ctube-api/search?q=...&page=<token>   24 videos per page
  GET /ctube-api/popular                     what's popular on YouTube in the UK
  GET /ctube-api/video?id=...                one video (for shared links)
"""
import http.server, json, os, re, sys, threading, time, urllib.error, urllib.parse, urllib.request

PORT = int(os.environ.get("CTUBE_PORT", "8746"))
KEY = os.environ.get("YT_KEY", "").strip()
REGION = os.environ.get("CTUBE_REGION", "GB")
DAILY_UNITS = int(os.environ.get("CTUBE_DAILY_UNITS", "9500"))   # Google's limit is 10,000 a day (resets at midnight Pacific time)
API = os.environ.get("CTUBE_API", "https://www.googleapis.com/youtube/v3/")
lock = threading.Lock()
cache = {}             # key -> (expires, data)
CACHE_MAX = 3000
used = {"day": "", "units": 0}
hits = {}              # ip -> [times]


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, file=sys.stderr, flush=True)


class Refused(Exception):
    def __init__(self, msg, code=400):
        super().__init__(msg); self.code = code


def pacific_day():
    return time.strftime("%Y-%m-%d", time.gmtime(time.time() - 8 * 3600))


def spend(units):
    with lock:
        d = pacific_day()
        if used["day"] != d:
            used["day"], used["units"] = d, 0
        if used["units"] + units > DAILY_UNITS:
            raise Refused("quota", 503)
        used["units"] += units


def cached(key, ttl, make):
    now = time.time()
    with lock:
        c = cache.get(key)
        if c and c[0] > now:
            return c[1]
    data = make()
    with lock:
        if len(cache) >= CACHE_MAX:
            for k in sorted(cache, key=lambda k: cache[k][0])[: CACHE_MAX // 4]:
                cache.pop(k, None)
        cache[key] = (now + ttl, data)
    return data


def yt(path, units, **params):
    if not KEY:
        raise Refused("no-key", 503)
    spend(units)
    params["key"] = KEY
    url = API + path + "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={"User-Agent": "CTube (chausima.com/ctube)", "Accept": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        try:
            reason = json.load(e)["error"]["errors"][0]["reason"]
        except Exception:
            reason = str(e.code)
        log("YouTube API:", path, e.code, reason)
        if reason in ("quotaExceeded", "dailyLimitExceeded", "rateLimitExceeded"):
            with lock:
                used["units"] = DAILY_UNITS
            raise Refused("quota", 503)
        raise Refused("youtube", 502)
    except Exception as e:
        log("YouTube API:", path, e)
        raise Refused("youtube", 502)


def dur(iso):
    m = re.match(r"P(?:(\d+)D)?T?(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?", iso or "")
    if not m:
        return ""
    d, h, mi, s = (int(x or 0) for x in m.groups())
    h += d * 24
    return (f"{h}:{mi:02d}:{s:02d}" if h else f"{mi}:{s:02d}") if (h or mi or s) else ""


def videos(ids):
    """full details (views, length) for up to 50 video ids, in the same order"""
    if not ids:
        return []
    j = yt("videos", 1, part="snippet,statistics,contentDetails,status", id=",".join(ids), maxResults=50)
    by = {}
    for v in j.get("items", []):
        sn, st, cd = v.get("snippet", {}), v.get("statistics", {}), v.get("contentDetails", {})
        if not v.get("status", {}).get("embeddable", True):
            continue   # can't be played in YouTube's player on another site
        if sn.get("liveBroadcastContent") == "upcoming":
            continue
        by[v["id"]] = {"id": v["id"], "t": sn.get("title", ""), "ch": sn.get("channelTitle", ""), "chId": sn.get("channelId", ""),
                       "p": sn.get("publishedAt", ""), "v": int(st.get("viewCount", 0) or 0), "len": dur(cd.get("duration")),
                       "live": sn.get("liveBroadcastContent") == "live", "d": (sn.get("description") or "")[:600]}
    return [by[i] for i in ids if i in by]


def search(q, page):
    def make():
        p = dict(part="id", type="video", maxResults=24, q=q, regionCode=REGION, relevanceLanguage="en")
        if page:
            p["pageToken"] = page
        j = yt("search", 100, **p)
        ids = [it["id"]["videoId"] for it in j.get("items", []) if it.get("id", {}).get("videoId")]
        return {"items": videos(ids), "next": j.get("nextPageToken", "")}
    return cached(("s", q.lower(), page), 6 * 3600, make)


def popular():
    def make():
        j = yt("videos", 1, part="id", chart="mostPopular", regionCode=REGION, maxResults=36)
        return {"items": videos([v["id"] for v in j.get("items", [])])}
    return cached(("pop",), 3600, make)


def one(vid):
    return cached(("v", vid), 24 * 3600, lambda: {"items": videos([vid])})


class H(http.server.BaseHTTPRequestHandler):
    server_version = "CTube"

    def log_message(self, *a):
        pass

    def send(self, code, body, cache_s=0):
        b = json.dumps(body, separators=(",", ":")).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.send_header("Cache-Control", f"public, max-age={cache_s}" if cache_s else "no-store")
        self.end_headers()
        self.wfile.write(b)

    def ip(self):
        return (self.headers.get("X-Forwarded-For") or self.client_address[0]).split(",")[0].strip()

    def limit(self, most=40, per=60):
        now, ip = time.time(), self.ip()
        with lock:
            t = [x for x in hits.get(ip, []) if x > now - per]
            if len(t) >= most:
                raise Refused("slow-down", 429)
            t.append(now); hits[ip] = t
            if len(hits) > 5000:
                hits.clear()

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        arg = lambda k: (q.get(k) or [""])[0]
        path = u.path.rstrip("/").replace("/ctube-api", "", 1) or "/"
        try:
            if path == "/health":
                return self.send(200, {"ok": True, "key": bool(KEY), "used_today": used["units"] if used["day"] == pacific_day() else 0})
            if path == "/search":
                text = re.sub(r"\s+", " ", arg("q")).strip()[:120]
                if not text:
                    raise Refused("empty")
                page = arg("page")
                if page and not re.fullmatch(r"[\w-]{1,60}", page):
                    raise Refused("bad-page")
                self.limit()
                return self.send(200, search(text, page), 600)
            if path == "/popular":
                self.limit()
                return self.send(200, popular(), 600)
            if path == "/video":
                vid = arg("id")
                if not re.fullmatch(r"[\w-]{11}", vid):
                    raise Refused("bad-id")
                self.limit()
                return self.send(200, one(vid), 3600)
            raise Refused("not-found", 404)
        except Refused as e:
            return self.send(e.code, {"error": str(e)})
        except Exception as e:
            log("error:", repr(e))
            return self.send(500, {"error": "server"})


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True


if __name__ == "__main__":
    log("CTube search on 127.0.0.1:%d (%s)" % (PORT, "API key set" if KEY else "NO API KEY: run sudo /usr/local/sbin/ctube-key"))
    Server(("127.0.0.1", PORT), H).serve_forever()
