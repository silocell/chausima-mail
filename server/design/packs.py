#!/usr/bin/env python3
"""Packs for the HWL Launcher: one zip per Chausima Design app, so the launcher can download every app while it
installs and open them straight away, offline.

  python3 packs.py [ROOT]        (ROOT defaults to /srv/chausima-design)

Writes ROOT/packs/<id>.zip (holding apps/<id>/... and apps/<id>-icon.png, the same paths as on the website) and
ROOT/packs/index.json: {"apps": {"<id>": {"version", "file", "size", "sha256"}}}. A pack is only rebuilt when its app's
version changes. Remix isn't packed: it runs on the server. Skips packing when the disk is nearly full.
"""
import hashlib, json, os, shutil, sys, zipfile

MIN_FREE_GB = float(os.environ.get("PACKS_MIN_FREE_GB", "10"))
STORE = (".part-", ".gz", ".png", ".jpg", ".jpeg", ".webp", ".woff2", ".zip", ".mp4", ".br")   # already squashed


def sha256(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def build(root, aid, out):
    tmp = out + ".new"
    with zipfile.ZipFile(tmp, "w", allowZip64=True) as z:
        base = os.path.join(root, "apps", aid)
        for d, dirs, files in os.walk(base):
            dirs.sort()
            for f in sorted(files):
                p = os.path.join(d, f)
                if os.path.islink(p) or f.endswith((".new", ".tmp")):
                    continue
                rel = os.path.relpath(p, root).replace(os.sep, "/")
                z.write(p, rel, zipfile.ZIP_STORED if any(s in f for s in STORE) else zipfile.ZIP_DEFLATED)
        icon = os.path.join(root, "apps", aid + "-icon.png")
        if os.path.isfile(icon):
            z.write(icon, "apps/%s-icon.png" % aid, zipfile.ZIP_STORED)
    os.replace(tmp, out)


def main(root):
    apps = json.load(open(os.path.join(root, "apps.json")))["apps"]
    pdir = os.path.join(root, "packs")
    os.makedirs(pdir, exist_ok=True)
    ipath = os.path.join(pdir, "index.json")
    try:
        old = json.load(open(ipath))["apps"]
    except (OSError, ValueError, KeyError):
        old = {}
    new = {}
    for a in apps:
        aid, web = a.get("id"), a.get("web") or ""
        if not aid or not web.startswith("/apps/") or not os.path.isfile(os.path.join(root, "apps", aid, "index.html")):
            continue                                  # not a browser app here (Remix runs on the server)
        version = "%s+b%s" % (a.get("version") or "?", a.get("brand") or a.get("brand_version") or "")
        out = os.path.join(pdir, aid + ".zip")
        if aid in old and old[aid].get("version") == version and os.path.isfile(out):
            new[aid] = old[aid]
            continue
        free = shutil.disk_usage(pdir).free / 1e9
        if free < MIN_FREE_GB:
            print("  %s: only %.1f GB free - not packing" % (aid, free))
            if aid in old and os.path.isfile(out):
                new[aid] = old[aid]
            continue
        try:
            build(root, aid, out)
        except OSError as e:
            print("  %s: couldn't pack (%s)" % (aid, e))
            if aid in old and os.path.isfile(out):
                new[aid] = old[aid]
            continue
        new[aid] = {"version": version, "file": "/packs/%s.zip" % aid, "size": os.path.getsize(out), "sha256": sha256(out)}
        print("  %s: packed (%.0f MB)" % (aid, new[aid]["size"] / 1e6))
    for f in os.listdir(pdir):                        # packs of apps that have gone
        if f.endswith(".zip") and f[:-4] not in new:
            os.remove(os.path.join(pdir, f))
    tmp = ipath + ".new"
    json.dump({"apps": new}, open(tmp, "w"), indent=1)
    os.replace(tmp, ipath)
    print("  %d packs, %.0f MB in all" % (len(new), sum(v["size"] for v in new.values()) / 1e6))


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "/srv/chausima-design")
