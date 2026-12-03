#!/usr/bin/env python3
"""Chausima Design: fetch the browser versions of ArtCraft's Crafting Apps (MIT or Apache-2.0)
and note their desktop downloads.

  python3 fetch.py ROOT            download/refresh into ROOT/apps/<id>/ and write ROOT/apps.json
  GITHUB_API=... python3 fetch.py   (tests point this at a fake server)

The apps are kept exactly as released (their ArtCraft branding is allowed only unmodified).
An app whose version hasn't changed isn't downloaded again. A failed download keeps the old copy.
"""
import io, json, os, re, shutil, sys, urllib.request, zipfile

API = os.environ.get("GITHUB_API", "https://api.github.com").rstrip("/")
OWNER = "storytold"

# id, repo, name on Chausima Design, what it's for, colour
APPS = [
    ("photo",  "photocraft",  "Photo",   "Edit pictures with layers, masks and text. Opens PSD files.", "#1f4fd8"),
    ("vector", "vectorcraft", "Vector",  "Logos, posters and illustrations that stay sharp at any size.", "#c8312b"),
    ("layout", "designcraft", "Layout",  "Magazines, newsletters and booklets, page by page.", "#1f8a55"),
    ("pdf",    "pdfcraft",    "PDF",     "Read, mark up, fill in and fix PDFs.", "#e08a12"),
    ("video",  "filmcraft",   "Video",   "Cut and edit videos on a timeline.", "#7a4fd8"),
    ("motion", "effectcraft", "Motion",  "Animated titles and motion graphics.", "#d8417a"),
    ("photos", "lightcraft",  "Photos",  "Sort, pick and touch up a whole photo library.", "#0f8a9a"),
]

UA = {"User-Agent": "chausima-design-installer", "Accept": "application/vnd.github+json"}


def get(url, timeout=60):
    with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=timeout) as r:
        return r.read()


def web_zip(rel):
    return next((a for a in rel.get("assets", []) if re.search(r"-web-[^/]*\.zip$", a["name"])), None)


def pick(releases, want):
    """Newest full release that has what we want, else the newest test release that has it."""
    ok = [r for r in releases if not r.get("draft") and want(r)]
    stable = [r for r in ok if not r.get("prerelease")]
    return (stable or ok or [None])[0]


def desktop(rel):
    """Best download per computer type: {"windows": {...}, "mac": {...}, "linux": {...}}."""
    out = {}
    rank = {"windows": [r"x64.*\.msi$", r"x64.*setup.*\.exe$", r"x64.*\.exe$", r"\.msi$", r"\.exe$"],
            "mac":     [r"universal.*\.dmg$", r"aarch64.*\.dmg$|arm64.*\.dmg$", r"\.dmg$"],
            "linux":   [r"x86_64.*\.AppImage$|amd64.*\.AppImage$", r"\.AppImage$", r"amd64.*\.deb$|x86_64.*\.deb$", r"\.deb$"]}
    names = [a for a in (rel or {}).get("assets", []) if not re.search(r"\.(sig|sha256|asc|txt|json)$", a["name"], re.I)]
    for os_, pats in rank.items():
        for p in pats:
            a = next((a for a in names if re.search(p, a["name"], re.I)), None)
            if a:
                out[os_] = {"file": a["name"], "url": a["browser_download_url"], "mb": round(a.get("size", 0) / 1048576)}
                break
    return out


def safe_extract(data, dest):
    """Unzip, refusing any file that would land outside dest. Returns the folder holding index.html."""
    z = zipfile.ZipFile(io.BytesIO(data))
    root = os.path.realpath(dest)
    for m in z.infolist():
        target = os.path.realpath(os.path.join(dest, m.filename))
        if target != root and not target.startswith(root + os.sep):
            raise ValueError("unsafe path in zip: " + m.filename)
        if m.external_attr >> 16 & 0o170000 == 0o120000:
            raise ValueError("link in zip: " + m.filename)
    z.extractall(dest)
    for here, _dirs, files in os.walk(dest):
        if "index.html" in files:
            return here
    raise ValueError("no index.html in the zip")


def main(root):
    os.makedirs(os.path.join(root, "apps"), exist_ok=True)
    old = {}
    try:
        old = {a["id"]: a for a in json.load(open(os.path.join(root, "apps.json")))["apps"]}
    except Exception:
        pass
    result = []
    for aid, repo, name, blurb, colour in APPS:
        entry = {"id": aid, "name": name, "blurb": blurb, "colour": colour, "repo": repo,
                 "source": f"https://github.com/{OWNER}/{repo}"}
        prev = old.get(aid, {})
        try:
            rels = json.loads(get(f"{API}/repos/{OWNER}/{repo}/releases?per_page=20"))
        except Exception as e:
            print(f"  {name}: couldn't check for updates ({e}); keeping what's there")
            if prev:
                result.append(prev)
            continue
        web = pick(rels, web_zip)
        dl = pick(rels, lambda r: bool(desktop(r)))
        entry["downloads"] = desktop(dl)
        entry["downloads_version"] = dl["tag_name"] if dl else None
        folder = os.path.join(root, "apps", aid)
        if web:
            entry["version"] = web["tag_name"]
            entry["test_release"] = bool(web.get("prerelease"))
            if prev.get("version") == web["tag_name"] and os.path.isfile(os.path.join(folder, "index.html")):
                print(f"  {name}: {web['tag_name']} (already up to date)")
                entry["web"] = f"/apps/{aid}/"
                entry["licences"] = prev.get("licences", [])
            else:
                a = web_zip(web)
                tmp = folder + ".new"
                shutil.rmtree(tmp, ignore_errors=True)
                os.makedirs(tmp)
                try:
                    site = safe_extract(get(a["browser_download_url"], timeout=600), tmp)
                    entry["licences"] = []
                    for f in ("LICENSE-MIT", "LICENSE-APACHE", "LICENSE", "NOTICE"):
                        try:
                            text = get(f"https://raw.githubusercontent.com/{OWNER}/{repo}/{web['tag_name']}/{f}")
                            open(os.path.join(site, "_" + f + ".txt"), "wb").write(text)
                            entry["licences"].append("_" + f + ".txt")
                        except Exception:
                            pass
                    shutil.rmtree(folder + ".old", ignore_errors=True)
                    if os.path.exists(folder):
                        os.rename(folder, folder + ".old")
                    shutil.move(site, folder)
                    shutil.rmtree(tmp, ignore_errors=True)
                    shutil.rmtree(folder + ".old", ignore_errors=True)
                    entry["web"] = f"/apps/{aid}/"
                    print(f"  {name}: {web['tag_name']} installed")
                except Exception as e:
                    shutil.rmtree(tmp, ignore_errors=True)
                    print(f"  {name}: download failed ({e}); keeping what's there")
                    if prev.get("web"):
                        entry.update(web=prev["web"], version=prev.get("version"), test_release=prev.get("test_release"), licences=prev.get("licences", []))
        else:
            print(f"  {name}: no browser version yet")
        if entry.get("web") or entry.get("downloads"):
            result.append(entry)
    tmpj = os.path.join(root, "apps.json.new")
    json.dump({"apps": result}, open(tmpj, "w"), indent=1)
    os.replace(tmpj, os.path.join(root, "apps.json"))
    print(f"  {sum(1 for a in result if a.get('web'))} apps in the browser, {sum(1 for a in result if a.get('downloads'))} with downloads")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "/srv/chausima-design")
