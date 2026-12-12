"""Recovery for a forgotten mail admin password (used by set-password.py --recovery).
Stalwart's own recovery: started with STALWART_RECOVERY_MODE=1 and STALWART_RECOVERY_ADMIN=user:password, only its
management page runs, and that one-time sign-in works. Here a temporary copy ("stalwart-recovery") is started on the
same data, on 127.0.0.1:18080 only, with a random one-time key that is never shown or saved. Mail is paused for
about a minute. Whatever happens, the copy is removed and the real mail server is started again."""
import base64, json, os, secrets, subprocess, sys, time, urllib.request

NAME, REAL, PORT = "stalwart-recovery", "stalwart", 18080
_started = False

def sh(*a, env=None):
    return subprocess.run(a, capture_output=True, text=True, env=env)

def start():
    global _started
    print("\nThis pauses Chausima Mail for about a minute (no mail is lost: other servers keep trying).")
    if (input("Type YES to go ahead: ").strip()) != "YES": sys.exit("Stopped. Nothing changed.")
    info = json.loads(sh("docker", "inspect", REAL).stdout or "[]")
    if not info: sys.exit("Can't find the mail server container. Nothing changed.")
    image = info[0]["Config"]["Image"]
    mounts = []
    for m in info[0]["Mounts"]:
        src = m["Name"] if m["Type"] == "volume" else m["Source"]
        mounts += ["-v", f"{src}:{m['Destination']}"]
    key = secrets.token_urlsafe(24)
    env = dict(os.environ, STALWART_RECOVERY_MODE="1", STALWART_RECOVERY_ADMIN=f"recovery:{key}")
    sh("docker", "rm", "-f", NAME)
    print("pausing the mail server..."); sh("docker", "stop", "-t", "30", REAL)
    _started = True
    r = sh("docker", "run", "-d", "--name", NAME, "-e", "STALWART_RECOVERY_MODE", "-e", "STALWART_RECOVERY_ADMIN",
           "-p", f"127.0.0.1:{PORT}:8080", *mounts, image, env=env)
    if r.returncode: finish(); sys.exit("The recovery copy didn't start: " + r.stderr.strip()[:200])
    base = f"http://127.0.0.1:{PORT}"
    for _ in range(60):
        try: urllib.request.urlopen(base + "/", timeout=2); break
        except urllib.error.HTTPError: break
        except Exception: time.sleep(1)
    else:
        finish(); sys.exit("The recovery copy didn't answer. Mail is back on. Nothing changed.")
    print("recovery copy is up")
    return "Basic " + base64.b64encode(f"recovery:{key}".encode()).decode(), base

def finish():
    global _started
    if not _started: return
    _started = False
    sh("docker", "rm", "-f", NAME)
    sh("docker", "start", REAL)
    for _ in range(40):
        st = sh("docker", "inspect", "-f", "{{.State.Health.Status}}", REAL).stdout.strip()
        if st in ("healthy", ""): break
        time.sleep(2)
    print("mail server is back on (" + (sh("docker", "inspect", "-f", "{{.State.Status}}", REAL).stdout.strip() or "?") + ")")
