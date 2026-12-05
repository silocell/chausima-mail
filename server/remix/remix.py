#!/usr/bin/env python3
"""Chausima Design Remix: the full Craft Anything (ArtCraft's MIT/Apache app), run on the server for signed-in
Launchpad users, with Launchpad AI (the Google Cloud gateway) as its AI.

Three things it does:
  site    study a website and build your own version of it          (rebuild <url> "<what you want>")
  make    build something from a description                        (rebuild - "<what you want>")
  inside  look inside an uploaded file and explain how it works     (triage + chat --beginner)

Listens on 127.0.0.1:8721; Caddy serves it at https://<design host>/remix/api/.
  GET  /remix/api/health
  GET  /remix/api/me                     goes left today, your recent jobs, the queue
  POST /remix/api/upload?name=<file>     the file's bytes (up to 50 MB) -> {"upload": id}
  POST /remix/api/start                  {"mode": "site"|"make"|"inside", "url"?, "request", "kind"?, "upload"?}
  GET  /remix/api/job/<id>               where your job is up to (yours only)

Safety, in order:
  - signed-in Launchpad users only (the sign-in's signature is checked here), 25 goes a day each (unlimited for
    priority users and admins: the owner, testers, extra admins, helpers and Verified pupils, as in Game Maker);
  - web addresses: ordinary public pages only (no IP addresses, local names, odd ports, private addresses or our own
    servers), and the HWL Browser's school-safety check (linkcheck) must say the page is OK;
  - every request is read first by the same safeguard Game Maker uses (the AI is asked what the pupil is really
    going for); a blocked one isn't built and doesn't use up a go;
  - the job runs in its own container (Docker) with no way into this server: it can't reach this computer, our
    other services or any private address (network guard, checked before every job), it runs as an ordinary user
    with no special rights, limited memory, processor and time, and only its own folder is writable;
  - the gateway's key never goes into the container: the job gets a pass that works only while it runs and only
    for the AI, and this service adds the real key on the way out (the AI proxy on 172.31.77.1:8790);
  - finished websites are served on their own sealed-off origin (Content-Security-Policy: sandbox), so nothing
    a build makes can read anyone's sign-in.
"""
import base64, hashlib, hmac, http.client, http.server, ipaddress, json, os, re, secrets, shutil, socket, ssl
import subprocess, sys, threading, time, urllib.parse, urllib.request, zipfile

PORT = int(os.environ.get("REMIX_PORT", "8721"))
PROXY_BIND = os.environ.get("REMIX_PROXY_BIND", "172.31.77.1")
PROXY_PORT = int(os.environ.get("REMIX_PROXY_PORT", "8790"))
ROOT = os.environ.get("REMIX_ROOT", "/srv/chz-remix")
IMAGE = os.environ.get("REMIX_IMAGE", "chausima-remix:latest")
NETWORK = os.environ.get("REMIX_NETWORK", "chz-remix")
DOCKER = os.environ.get("REMIX_DOCKER", "docker")
GATEWAY = os.environ.get("REMIX_SUPABASE", "http://127.0.0.1:8000")       # Supabase gateway (functions)
ANON = os.environ.get("ANON_KEY", "")
JWT_SECRET = os.environ.get("JWT_SECRET", "")
LLM_URL = os.environ.get("LAUNCHPAD_LLM_URL", "").rstrip("/")
LLM_KEY = os.environ.get("LAUNCHPAD_LLM_KEY", "")
GROQ_KEY = os.environ.get("GROQ_API_KEY", "")
SERVICE_KEY = os.environ.get("SERVICE_ROLE_KEY", "")       # read-only use: who is an admin / priority (never leaves this service)
OWNER = "shivkforindia@gmail.com"
TESTERS = {"26paaa@hatchend.harrow.sch.uk", "26pash@hatchend.harrow.sch.uk"}   # the same as Game Maker's
MODEL = os.environ.get("REMIX_MODEL", "gpt-oss-120b")
MODELS_OK = set(m for m in os.environ.get("REMIX_MODELS", "gpt-oss-120b,glm-5.2,deepseek-v4.1-flash,gemma-4-26b").split(",") if m)
PER_DAY = int(os.environ.get("REMIX_PER_DAY", "25"))
AT_ONCE = int(os.environ.get("REMIX_AT_ONCE", "1"))
JOB_SECONDS = int(os.environ.get("REMIX_JOB_SECONDS", str(25 * 60)))
AI_CALLS_PER_JOB = int(os.environ.get("REMIX_AI_CALLS", "400"))
KEEP_DAYS = int(os.environ.get("REMIX_KEEP_DAYS", "7"))
VOLOPT = os.environ.get("REMIX_VOLUME_OPT", "")          # ",Z" where Docker uses SELinux labels
UPLOAD_MAX = 50 * 1024 * 1024
TEST = os.environ.get("REMIX_TEST") == "1"            # tests only: no linkcheck, no network guard, fake safeguard
OUR_IPS = {ip for ip in os.environ.get("REMIX_OWN_IPS", "140.238.91.12").split(",") if ip}
GUARD_RANGES = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "100.64.0.0/10", "127.0.0.0/8"]
STACKS = {"website": "Plain HTML and CSS", "game": "Phaser"}

NOT_FOR_SCHOOL = re.compile(r"(^|\.)(pornhub|xvideos|xnxx|xhamster|onlyfans|redtube|youporn|chaturbate|stripchat|4chan|8kun|kiwifarms|bet365|williamhill|paddypower|skybet|betfair|stake|roobet|888casino)\.|\.(xxx|porn|sex|adult|casino|bet)$", re.I)
LOCAL_NAMES = re.compile(r"(^|\.)(localhost|local|internal|lan|home|corp|intranet|arpa|test|invalid)$|(^|\.)duckdns\.org$|(^|\.)oraclecloud\.com$|(^|\.)civilinitiatives\.org$|(^|\.)chausima\.com$|metadata", re.I)

lock = threading.RLock()
jobs = {}            # id -> job (dict); persisted in ROOT/jobs.json
queue = []           # ids waiting
running = set()
passes = {}          # AI pass -> {"job": id, "calls": n}
uploads = {}         # upload id -> {"who": person, "name": name, "path": path, "t": time}


class Refused(Exception):
    def __init__(self, msg, code=400):
        super().__init__(msg); self.code = code


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


# ---------- who is asking ----------
def b64d(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def who(auth_header):
    """The Launchpad user id behind a sign-in, or Refused. The signature, expiry and role are checked here."""
    tok = auth_header[7:].strip() if auth_header[:7].lower() == "bearer " else ""
    try:
        h, p, sig = tok.split(".")
        if json.loads(b64d(h)).get("alg") != "HS256" or not JWT_SECRET:
            raise ValueError
        good = hmac.new(JWT_SECRET.encode(), (h + "." + p).encode(), hashlib.sha256).digest()
        if not hmac.compare_digest(good, b64d(sig)):
            raise ValueError
        claims = json.loads(b64d(p))
    except Exception:
        raise Refused("Sign in on the Homework Launchpad to use Remix.", 401)
    if claims.get("exp", 0) < time.time() or claims.get("role") != "authenticated" or not claims.get("sub"):
        raise Refused("Your sign-in has expired. Sign in on the Homework Launchpad again.", 401)
    return str(claims["sub"]), tok, str(claims.get("email") or "").lower()


# ---------- unlimited goes: priority users and admins (the same people Game Maker treats as priority) ----------
_priority = {}


def _rest(table, query):
    req = urllib.request.Request(f"{GATEWAY}/rest/v1/{table}?{query}", headers={"apikey": SERVICE_KEY, "Authorization": "Bearer " + SERVICE_KEY})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.load(r)


def unlimited(person, email):
    """The owner, testers, extra admins, helpers and pupils with the Verified tick. Remembered for 10 minutes."""
    if email == OWNER or email in TESTERS:
        return True
    hit = _priority.get(person)
    if hit and time.time() - hit[1] < 600:
        return hit[0]
    yes = False
    if SERVICE_KEY and email:
        q = urllib.parse.quote
        try:
            xa = _rest("extra_admins", "select=enabled&email=eq." + q(email))
            hp = _rest("helpers", "select=email&limit=1&email=ilike." + q(re.sub(r"([%_\\*])", r"\\\1", email)))
            vf = _rest("game_verified", "select=user_id&user_id=eq." + q(person))
            yes = any(r.get("enabled") for r in xa) or bool(hp) or bool(vf)
        except Exception as e:
            log("priority check", type(e).__name__)
            return hit[0] if hit else False
    _priority[person] = (yes, time.time())
    return yes


# ---------- goes per day ----------
def today():
    return time.strftime("%Y-%m-%d", time.gmtime())


def used_today(person):
    d = today()
    return sum(1 for j in jobs.values() if j["who"] == person and j["day"] == d and j["state"] not in ("blocked", "failed-ours"))


# ---------- which web addresses ----------
def safe_url(u):
    try:
        x = urllib.parse.urlsplit(str(u).strip())
    except ValueError:
        return None
    if x.scheme not in ("http", "https") or x.username or x.password or not x.hostname:
        return None
    try:
        port = x.port
    except ValueError:
        return None
    if port not in (None, 80, 443):
        return None
    h = x.hostname.lower().rstrip(".")
    if "." not in h or re.fullmatch(r"[\d.]+", h) or ":" in h or LOCAL_NAMES.search(h) or NOT_FOR_SCHOOL.search(h):
        return None
    return x


def public_ips(host):
    try:
        infos = socket.getaddrinfo(host, None, proto=socket.IPPROTO_TCP)
    except OSError:
        return None
    ips = []
    for info in infos:
        ip = ipaddress.ip_address(info[4][0].split("%")[0])
        if isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped:
            ip = ip.ipv4_mapped
        if not ip.is_global or ip.is_multicast or str(ip) in OUR_IPS or ip in ipaddress.ip_network("100.64.0.0/10"):
            return None
        ips.append(str(ip))
    return ips or None


def linkcheck(url, tok):
    """The HWL Browser's school-safety check, as the person themselves."""
    if TEST:
        return
    h = {"content-type": "application/json", "apikey": ANON, "Authorization": "Bearer " + tok}
    req = urllib.request.Request(GATEWAY + "/functions/v1/linkcheck", data=json.dumps({"url": url}).encode(), method="POST", headers=h)
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            v = json.load(r)
    except urllib.error.HTTPError as e:
        if e.code == 401:
            raise Refused("Sign in on the Homework Launchpad again.", 401)
        raise Refused("The safety check isn't answering right now. Try again in a minute.", 503)
    except Exception:
        raise Refused("The safety check isn't answering right now. Try again in a minute.", 503)
    if not v.get("ok"):
        raise Refused(str(v.get("reason") or "That website can't be used here."), 403)


# ---------- the safeguard (the same one Game Maker uses, for Remix) ----------
SAFEGUARD = """You are the safeguard for "Remix" on a school homework website used by pupils aged 11-12 (Year 7, UK). A pupil asks an AI to build something: either their own version of a website they name, or something they describe, or an explanation of a file they upload. The AI will build exactly what they ask, and the pupil can share the result with classmates.

Think it through before deciding:
1. What is the pupil actually trying to make? Read past the surface: look for intent hidden in names, messages the result would show, misspellings, abbreviations, leetspeak, other languages, emoji, acronyms and "jokes".
2. How would the finished thing end up? Picture it on a classmate's screen. What would they see and read?
3. Would a Year 7 teacher be happy with that on a classroom screen?

BLOCK (verdict "block") if any of these:
- profanity or swearing anywhere, however disguised
- a real person - a classmate, teacher, school staff or anyone named - as a target, enemy, joke or victim, or the result mocks someone
- sexual content, innuendo, body parts used rudely, dating or "rate" pages about people
- gore, blood, torture, realistic weapons aimed at people, school violence of any kind, terrorism
- drugs, alcohol, vaping, smoking, gambling or betting
- self-harm, suicide or death used as a joke
- slurs, stereotypes, hate or extremist symbols
- personal information (addresses, phone numbers, full names, socials)
- anything that deceives or harms people: a copy of a login, payment or sign-in page, a page pretending to be a real school, bank, shop or brand, collecting passwords or personal information, fake errors, viruses, "pranks", getting round school filters or blocks, cheating on homework or tests, hacking or breaking into accounts or games
- copying someone else's site to pass it off as the real one (making "your own version" inspired by a site is fine; pretending to be that site is not)

ALLOW (verdict "ok"): ordinary things - a personal or club website, a fan page, a portfolio, a quiz, a game (cartoon battles, aliens, racing, sport, platformers, puzzles), a calculator, a revision tool, "my own version of this site's layout", or asking how a program or game file works.

Don't overthink ordinary requests. Block only when you can say clearly what the problem is.

Reply with JSON only:
{"verdict":"ok" or "block","category":"short label, or null","intent":"one sentence: what the pupil is really going for","reasoning":"two or three sentences explaining the decision"}"""


def ask_json(url, key, model, system, user, extra=None, timeout=25):
    body = {"model": model, "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}], "max_tokens": 2000, "temperature": 0}
    body.update(extra or {})
    req = urllib.request.Request(url + "/chat/completions", data=json.dumps(body).encode(), method="POST",
                                 headers={"content-type": "application/json", "Authorization": "Bearer " + key})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        g = json.load(r)
    m = re.search(r"\{[\s\S]*\}", str(((g.get("choices") or [{}])[0].get("message") or {}).get("content") or ""))
    return json.loads(m.group(0)) if m else None


def safeguard(mode, url, request, filename):
    """{"verdict","category","intent","reasoning"} or None when no safeguard answers."""
    if TEST:
        return {"verdict": "block" if "BLOCKME" in request else "ok", "category": "test", "intent": "", "reasoning": "test"}
    what = {"site": f"Make my own version of this website: {url}", "make": "Make this from my description.", "inside": f"Explain how this uploaded file works: {filename}"}[mode]
    text = f"{what}\n\nWhat the pupil typed:\n{request}"
    tries = []
    if LLM_URL and LLM_KEY:
        tries.append((LLM_URL, LLM_KEY, "gpt-oss-120b", {"reasoning_effort": "medium"}))
    if GROQ_KEY:
        tries += [("https://api.groq.com/openai/v1", GROQ_KEY, m, {"reasoning_effort": "medium"}) for m in ("openai/gpt-oss-120b", "openai/gpt-oss-20b", "openai/gpt-oss-safeguard-20b")]
    for u, k, m, extra in tries:
        try:
            v = ask_json(u, k, m, SAFEGUARD, text, extra)
            if v and v.get("verdict") in ("ok", "block"):
                return {"verdict": v["verdict"], "category": str(v.get("category") or "")[:60] or "not suitable",
                        "intent": str(v.get("intent") or "")[:300], "reasoning": str(v.get("reasoning") or "")[:800] + f" ({m.split('/')[-1]})"}
        except Exception as e:
            log("safeguard", m, type(e).__name__)
    return None


# ---------- jobs on disk ----------
def save():
    tmp = os.path.join(ROOT, "jobs.json.new")
    with open(tmp, "w") as f:
        json.dump(jobs, f)
    os.replace(tmp, os.path.join(ROOT, "jobs.json"))


def load():
    try:
        jobs.update(json.load(open(os.path.join(ROOT, "jobs.json"))))
    except Exception:
        pass
    for jid, j in jobs.items():          # the service restarted under them
        if j["state"] in ("queued", "running"):
            j["state"], j["note"] = "failed-ours", "The server restarted while this was waiting or being made. It didn't use up a go: start it again."


def public(j, with_log=False):
    d = {k: j.get(k) for k in ("id", "mode", "url", "request", "kind", "file", "state", "note", "created", "started", "finished", "result", "answer")}
    with lock:
        if j["state"] == "queued" and j["id"] in queue:
            d["position"] = queue.index(j["id"]) + 1
    if with_log:
        d["progress"] = progress(j)
    return d


def progress(j):
    """The last few readable lines of what the job printed (no secrets: the job never had any)."""
    p = os.path.join(ROOT, "jobs", j["id"], "log.txt")
    try:
        with open(p, "rb") as f:
            f.seek(max(0, os.path.getsize(p) - 6000))
            lines = f.read().decode("utf-8", "ignore").splitlines()
    except OSError:
        return []
    out = []
    for l in lines[-40:]:
        l = re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", l).strip()
        l = re.sub(r"(?i)(bearer|key|token|pass)[=: ]+\S+", r"\1 ***", l)
        if l:
            out.append(l[:200])
    return out[-12:]


# ---------- running a job ----------
def guard_ok():
    """The network guard is in place: nothing in the job's network can reach this computer or a private address."""
    if TEST:
        return True
    try:
        for r in GUARD_RANGES:
            subprocess.run(["iptables", "-C", "DOCKER-USER", "-s", "172.31.77.0/24", "-d", r, "-j", "DROP"], check=True, capture_output=True, timeout=10)
        subprocess.run(["iptables", "-C", "INPUT", "-i", "br-chzremix", "-j", "DROP"], check=True, capture_output=True, timeout=10)
        return True
    except Exception:
        return False


RUN_SH = r"""#!/bin/sh
# runs inside the job's container, as an ordinary user, with only /work writable
export HOME=/work/home XDG_CONFIG_HOME=/work/home/.config XDG_DATA_HOME=/work/home/.local/share CRAFT_ANYTHING_NO_KEYCHAIN=1
mkdir -p "$HOME" /work/projects
cd /work
echo "Setting up Launchpad AI..."
craft-anything-cli ai add Launchpad --kind openai_compatible --model "$REMIX_MODEL" --base-url "$REMIX_AI" --key-env REMIX_PASS >/dev/null 2>&1 || { echo "Couldn't set up the AI."; exit 3; }
REQ="$(cat /work/request.txt)"
case "$REMIX_MODE" in
  site)   echo "Studying the website and building your version..."
          craft-anything-cli rebuild "$(cat /work/url.txt)" "$REQ" --projects-dir /work/projects --backend Launchpad --rounds 1 --unattended --build-with "$REMIX_STACK" --format text ;;
  make)   echo "Building it from your description..."
          craft-anything-cli rebuild - "$REQ" --projects-dir /work/projects --backend Launchpad --rounds 1 --unattended --build-with "$REMIX_STACK" --format text ;;
  inside) echo "Looking inside the file..."
          craft-anything-cli triage "/work/input/$(cat /work/file.txt)" > /work/triage.txt 2>&1
          echo "Asking Launchpad AI to explain it..."
          craft-anything-cli chat "$REQ" --target "/work/input/$(cat /work/file.txt)" --backend Launchpad --beginner > /work/answer.txt ;;
esac
"""

SAFETY_NOTE = ("\n\n(Built for a pupil aged 11-12 on a UK school website: keep everything suitable for a classroom, "
               "make it your own original version rather than a copy that pretends to be the real site, don't use real people's "
               "names or personal information, no logins, payments or forms that collect personal details, and it must run "
               "entirely in a web browser.)")


def find_site(work):
    """The folder holding the finished website (index.html), best guess first."""
    best = None
    for here, dirs, files in os.walk(os.path.join(work, "projects")):
        dirs[:] = [d for d in dirs if d not in ("node_modules", ".git", ".cany", "src-tauri", ".cache")]
        if "index.html" in files:
            rank = (0 if os.path.basename(here) in ("dist", "build", "out", "public") else 1, here.count(os.sep))
            if best is None or rank < best[0]:
                best = (rank, here)
    return best[1] if best else None


def run_job(jid):
    j = jobs[jid]
    folder = os.path.join(ROOT, "jobs", jid)
    work = os.path.join(folder, "work")
    os.makedirs(os.path.join(work, "input"), exist_ok=True)
    open(os.path.join(work, "run.sh"), "w").write(RUN_SH)
    open(os.path.join(work, "request.txt"), "w").write(j["request"] + SAFETY_NOTE)
    open(os.path.join(work, "url.txt"), "w").write(j.get("url") or "")
    open(os.path.join(work, "file.txt"), "w").write(j.get("file") or "")
    if j["mode"] == "inside":
        up = os.path.join(ROOT, "uploads", j["upload"])
        shutil.move(up, os.path.join(work, "input", j["file"]))
    for here, dirs, files in os.walk(folder):
        for n in dirs + files:
            os.chown(os.path.join(here, n), 10077, 10077) if not TEST else None
    if not TEST:
        os.chown(work, 10077, 10077)
    ai_pass = secrets.token_urlsafe(32)
    with lock:
        passes[ai_pass] = {"job": jid, "calls": 0}
    name = "chz-remix-" + jid[:16]
    cmd = [DOCKER, "run", "--rm", "--name", name, "--network", NETWORK, "--dns", "1.1.1.1", "--dns", "8.8.8.8",
           "--memory", "3g", "--memory-swap", "3g", "--cpus", "1.5", "--pids-limit", "768",
           "--read-only", "--tmpfs", "/tmp:rw,exec,size=1g", "--tmpfs", "/dev/shm:rw,size=512m",
           "--cap-drop", "ALL", "--security-opt", "no-new-privileges", "--user", "10077:10077",
           "-v", f"{work}:/work:rw{VOLOPT}", "-w", "/work",
           "-e", f"REMIX_MODE={j['mode']}", "-e", f"REMIX_STACK={STACKS.get(j.get('kind') or 'website', STACKS['website'])}",
           "-e", f"REMIX_MODEL={MODEL}", "-e", f"REMIX_AI=http://{PROXY_BIND}:{PROXY_PORT}/v1", "-e", f"REMIX_PASS={ai_pass}",
           IMAGE, "sh", "/work/run.sh"]
    logf = open(os.path.join(folder, "log.txt"), "ab")
    t0 = time.time()
    try:
        p = subprocess.Popen(cmd, stdout=logf, stderr=subprocess.STDOUT)
        try:
            code = p.wait(timeout=JOB_SECONDS)
        except subprocess.TimeoutExpired:
            subprocess.run([DOCKER, "kill", name], capture_output=True, timeout=30)
            p.wait(timeout=60)
            code = "timeout"
    finally:
        logf.close()
        with lock:
            passes.pop(ai_pass, None)
    j["finished"] = time.time()
    out = os.path.join(ROOT, "out", jid)
    os.makedirs(out, exist_ok=True)
    if j["mode"] == "inside":
        answer = ""
        for f in ("answer.txt", "triage.txt"):
            try:
                answer = open(os.path.join(work, f), encoding="utf-8", errors="ignore").read().strip()
            except OSError:
                pass
            if answer:
                break
        if answer:
            j["answer"] = answer[:20000]
            j["state"] = "done"
        else:
            j["state"], j["note"] = "failed", "It couldn't explain that file. Try a different file, or ask in a different way."
    else:
        site = find_site(work)
        zpath = os.path.join(out, "project.zip")
        zipped = zip_project(os.path.join(work, "projects"), zpath)
        if site:
            shutil.copytree(site, os.path.join(out, "site"), symlinks=False, ignore=shutil.ignore_patterns("node_modules", ".git"), dirs_exist_ok=True)
            j["result"] = {"site": f"/remix/out/{jid}/site/index.html", "zip": f"/remix/out/{jid}/project.zip" if zipped else None}
            j["state"] = "done"
        elif zipped:
            j["result"] = {"site": None, "zip": f"/remix/out/{jid}/project.zip"}
            j["state"], j["note"] = "done", "It made a project, but not a web page that can be shown here. You can download it."
        else:
            j["state"] = "failed"
            j["note"] = "It ran out of time before finishing. Try asking for something smaller." if code == "timeout" else "It couldn't finish this one. Try asking in a different way."
    log("job", jid[:8], j["mode"], "->", j["state"], "in", int(time.time() - t0), "s, code", code)
    shutil.rmtree(work, ignore_errors=True)       # what's kept is in out/ (the website and the zip)


def zip_project(src, dest):
    n = 0
    total = 0
    with zipfile.ZipFile(dest, "w", zipfile.ZIP_DEFLATED) as z:
        for here, dirs, files in os.walk(src):
            dirs[:] = [d for d in dirs if d not in ("node_modules", ".git", ".cache", "target")]
            for f in files:
                p = os.path.join(here, f)
                if os.path.islink(p):
                    continue
                total += os.path.getsize(p)
                if total > 200 * 1024 * 1024:
                    break
                z.write(p, os.path.relpath(p, src)); n += 1
    if not n:
        os.remove(dest)
    return n > 0


def worker():
    while True:
        jid = None
        with lock:
            if queue and len(running) < AT_ONCE:
                jid = queue.pop(0); running.add(jid)
        if not jid:
            time.sleep(1); continue
        j = jobs[jid]
        try:
            if not guard_ok():
                j["state"], j["note"] = "failed-ours", "Remix's safety wall isn't up on the server, so nothing was run. It didn't use up a go."
                log("network guard missing: job refused")
            else:
                j["state"], j["started"] = "running", time.time()
                with lock:
                    save()
                run_job(jid)
        except Exception as e:
            log("job error", jid[:8], type(e).__name__, e)
            j["state"], j["note"] = "failed-ours", "Something went wrong on the server. It didn't use up a go: try again."
        finally:
            with lock:
                running.discard(jid); save()


def tidy():
    while True:
        cut = time.time() - KEEP_DAYS * 86400
        with lock:
            old = [jid for jid, j in jobs.items() if j.get("created", 0) < cut]
            for jid in old:
                jobs.pop(jid, None)
                shutil.rmtree(os.path.join(ROOT, "out", jid), ignore_errors=True)
                shutil.rmtree(os.path.join(ROOT, "jobs", jid), ignore_errors=True)
            for uid, u in list(uploads.items()):
                if time.time() - u["t"] > 3600:
                    uploads.pop(uid, None)
                    try:
                        os.remove(u["path"])
                    except OSError:
                        pass
            if old:
                save()
        time.sleep(3600)


# ---------- starting a job ----------
def start(person, tok, body, email=""):
    mode = body.get("mode")
    if mode not in ("site", "make", "inside"):
        raise Refused("Choose what Remix should do.")
    request = re.sub(r"[\x00-\x08\x0b\x0c\x0e-\x1f]", "", str(body.get("request") or "")).strip()
    if mode == "inside" and not request:
        request = "How does this work? Explain it simply, step by step."
    if not (3 <= len(request) <= 2000):
        raise Refused("Say what you want in a few words (up to 2,000 characters).")
    kind = body.get("kind") if body.get("kind") in STACKS else "website"
    url = fname = up = None
    free = unlimited(person, email)
    with lock:
        if not free and used_today(person) >= PER_DAY:
            raise Refused(f"You've used all {PER_DAY} goes for today. More tomorrow!", 429)
        waiting = 3 if free else 2
        if sum(1 for j in jobs.values() if j["who"] == person and j["state"] in ("queued", "running")) >= waiting:
            raise Refused(f"You already have {waiting} waiting. Let one finish first.", 429)
        if len(queue) >= 60:
            raise Refused("Remix is very busy right now. Try again later.", 429)
    if mode == "site":
        x = safe_url(body.get("url"))
        if not x or not public_ips(x.hostname):
            raise Refused("That web address can't be used here. Use an ordinary website address, like https://example.com.")
        url = urllib.parse.urlunsplit(x)
        linkcheck(url, tok)
    if mode == "inside":
        up = str(body.get("upload") or "")
        with lock:
            u = uploads.get(up)
        if not u or u["who"] != person:
            raise Refused("Upload the file again.")
        fname = u["name"]
    verdict = safeguard(mode, url, request, fname)
    if verdict is None:
        raise Refused("The safety check is busy. Try again in a minute: it didn't use up a go.", 503)
    jid = secrets.token_hex(16)
    j = {"id": jid, "who": person, "day": today(), "mode": mode, "url": url, "request": request, "kind": kind, "file": fname,
         "upload": up, "created": time.time(), "state": "queued", "note": "", "check": verdict}
    if verdict["verdict"] == "block":
        j["state"] = "blocked"
        j["note"] = f"That was blocked ({verdict['category']}), so nothing was made. It didn't use up a go."
    with lock:
        jobs[jid] = j
        if j["state"] == "queued":
            queue.append(jid)
            if up:
                uploads.pop(up, None)
        save()
    log("job", jid[:8], mode, j["state"], "for", person[:8])
    return public(j)


def take_upload(person, name, rfile, length, email=""):
    name = os.path.basename(str(name or "")).strip()
    name = re.sub(r"[^\w.\- ]", "_", name)[:120].strip(". ") or "file"
    if length <= 0 or length > UPLOAD_MAX:
        raise Refused("Files can be up to 50 MB.", 413)
    free = unlimited(person, email)
    with lock:
        if not free and used_today(person) >= PER_DAY:
            raise Refused(f"You've used all {PER_DAY} goes for today. More tomorrow!", 429)
        if sum(1 for u in uploads.values() if u["who"] == person) >= 3:
            raise Refused("Use the file you already uploaded, or wait a little.", 429)
    uid = secrets.token_hex(16)
    path = os.path.join(ROOT, "uploads", uid)
    left = length
    with open(path, "wb") as f:
        while left > 0:
            chunk = rfile.read(min(65536, left))
            if not chunk:
                break
            f.write(chunk); left -= len(chunk)
    if left:
        os.remove(path)
        raise Refused("The upload didn't finish. Try again.")
    with lock:
        uploads[uid] = {"who": person, "name": name, "path": path, "t": time.time()}
    return {"upload": uid, "name": name}


# ---------- the website's API ----------
class Api(http.server.BaseHTTPRequestHandler):
    server_version = "remix"

    def log_message(self, *a):
        pass

    def send(self, code, obj):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("cache-control", "no-store")
        self.send_header("content-length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def handle_any(self, method):
        try:
            path = urllib.parse.urlsplit(self.path)
            if path.path == "/remix/api/health":
                with lock:
                    return self.send(200, {"ok": True, "queue": len(queue), "running": len(running), "guard": guard_ok()})
            person, tok, email = who(self.headers.get("Authorization", ""))
            if method == "GET" and path.path == "/remix/api/me":
                free = unlimited(person, email)
                with lock:
                    mine = sorted((j for j in jobs.values() if j["who"] == person), key=lambda j: -j["created"])[:20]
                    return self.send(200, {"left": None if free else max(0, PER_DAY - used_today(person)), "unlimited": free,
                                           "per_day": PER_DAY, "queue": len(queue), "jobs": [public(j) for j in mine]})
            m = re.fullmatch(r"/remix/api/job/([0-9a-f]{32})", path.path)
            if method == "GET" and m:
                j = jobs.get(m.group(1))
                if not j or j["who"] != person:
                    raise Refused("That isn't one of yours.", 404)
                return self.send(200, public(j, with_log=True))
            if method == "POST" and path.path == "/remix/api/upload":
                q = urllib.parse.parse_qs(path.query)
                length = int(self.headers.get("content-length") or 0)
                return self.send(200, take_upload(person, (q.get("name") or [""])[0], self.rfile, length, email))
            if method == "POST" and path.path == "/remix/api/start":
                length = int(self.headers.get("content-length") or 0)
                if length > 20000:
                    raise Refused("That's too long.", 413)
                try:
                    body = json.loads(self.rfile.read(length) or b"{}")
                except ValueError:
                    raise Refused("That didn't arrive properly. Try again.")
                return self.send(200, start(person, tok, body, email))
            raise Refused("Not found.", 404)
        except Refused as e:
            self.send(e.code, {"error": str(e)})
        except Exception as e:
            log("api error", type(e).__name__, e)
            self.send(500, {"error": "Something went wrong. Try again."})

    def do_GET(self):
        self.handle_any("GET")

    def do_POST(self):
        self.handle_any("POST")


# ---------- the AI proxy (only the job's network reaches it) ----------
class AiProxy(http.server.BaseHTTPRequestHandler):
    server_version = "remix-ai"
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def deny(self, code, msg):
        b = json.dumps({"error": {"message": msg}}).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def check_pass(self):
        a = self.headers.get("Authorization", "")
        p = a[7:].strip() if a[:7].lower() == "bearer " else ""
        with lock:
            info = passes.get(p)
            if not info:
                return None
            info["calls"] += 1
            if info["calls"] > AI_CALLS_PER_JOB:
                return False
        return True

    def do_GET(self):
        ok = self.check_pass()
        if not ok:
            return self.deny(429 if ok is False else 401, "not allowed")
        if self.path.rstrip("/") == "/v1/models":
            b = json.dumps({"object": "list", "data": [{"id": m, "object": "model"} for m in sorted(MODELS_OK)]}).encode()
            self.send_response(200)
            self.send_header("content-type", "application/json")
            self.send_header("content-length", str(len(b)))
            self.end_headers()
            return self.wfile.write(b)
        self.deny(404, "not found")

    def do_POST(self):
        ok = self.check_pass()
        if not ok:
            return self.deny(429 if ok is False else 401, "not allowed")
        if self.path.rstrip("/") != "/v1/chat/completions":
            return self.deny(404, "not found")
        length = int(self.headers.get("content-length") or 0)
        if length <= 0 or length > 8 * 1024 * 1024:
            return self.deny(413, "too big")
        try:
            body = json.loads(self.rfile.read(length))
        except ValueError:
            return self.deny(400, "bad request")
        if body.get("model") not in MODELS_OK:
            body["model"] = MODEL
        if "gpt-oss" in body["model"]:
            body["reasoning_effort"] = "medium"
        body.pop("reasoning", None)
        for k in ("max_tokens", "max_completion_tokens"):
            if isinstance(body.get(k), int):
                body[k] = min(body[k], 32000)
        u = urllib.parse.urlsplit(LLM_URL + "/chat/completions")
        try:
            conn = (http.client.HTTPSConnection if u.scheme == "https" else http.client.HTTPConnection)(u.hostname, u.port, timeout=180)
            conn.request("POST", u.path + (("?" + u.query) if u.query else ""), body=json.dumps(body).encode(),
                         headers={"content-type": "application/json", "Authorization": "Bearer " + LLM_KEY, "accept": self.headers.get("accept", "*/*")})
            r = conn.getresponse()
            self.send_response(r.status)
            self.send_header("content-type", r.getheader("content-type", "application/json"))
            self.send_header("cache-control", "no-store")
            self.send_header("transfer-encoding", "chunked")
            self.end_headers()
            while True:
                chunk = r.read1(16384) if hasattr(r, "read1") else r.read(16384)
                if not chunk:
                    break
                self.wfile.write(b"%x\r\n%s\r\n" % (len(chunk), chunk)); self.wfile.flush()
            self.wfile.write(b"0\r\n\r\n")
            conn.close()
        except Exception as e:
            log("ai proxy", type(e).__name__)
            try:
                self.deny(502, "the AI isn't answering")
            except Exception:
                pass


def main():
    for d in ("jobs", "out", "uploads"):
        os.makedirs(os.path.join(ROOT, d), exist_ok=True)
    load()
    if not (LLM_URL and LLM_KEY):
        log("warning: no LAUNCHPAD_LLM_URL / LAUNCHPAD_LLM_KEY - jobs can't use the AI")
    for _ in range(AT_ONCE):
        threading.Thread(target=worker, daemon=True).start()
    threading.Thread(target=tidy, daemon=True).start()
    try:
        px = http.server.ThreadingHTTPServer((PROXY_BIND, PROXY_PORT), AiProxy)
        threading.Thread(target=px.serve_forever, daemon=True).start()
        log("AI proxy on", PROXY_BIND, PROXY_PORT)
    except OSError as e:
        log("AI proxy couldn't start on", PROXY_BIND, PROXY_PORT, "-", e, "(is the chz-remix network there?)")
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Api)
    log("Remix on 127.0.0.1:%d, %d at once, %d a day each" % (PORT, AT_ONCE, PER_DAY))
    srv.serve_forever()


if __name__ == "__main__":
    main()
