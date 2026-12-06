#!/usr/bin/env python3
"""Chausima Design: fetch the browser versions of ArtCraft's Crafting Apps (MIT or Apache-2.0)
and note their desktop downloads.

  python3 fetch.py ROOT            download/refresh into ROOT/apps/<id>/ and write ROOT/apps.json
  GITHUB_API=... python3 fetch.py   (tests point this at a fake server)

The ArtCraft name, mark and links inside each app are replaced with Chausima Design's (brand.py): the
ArtCraft brand licence requires that of a modified version. Each app keeps its own icon (MIT/Apache artwork),
and each app's licence and notice files are kept in its folder, as MIT and Apache-2.0 require.
An app whose version hasn't changed isn't downloaded again. A failed download keeps the old copy.
"""
import io, json, os, re, shutil, sys, time, urllib.request, zipfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import brand

API = os.environ.get("GITHUB_API", "https://api.github.com").rstrip("/")
RAW = os.environ.get("GITHUB_RAW", "https://raw.githubusercontent.com").rstrip("/")
OWNER = "storytold"

# id (lowercase letters only: Caddy's rules rely on it), repo, name on Chausima Design, what it's for, colour,
# the name its icon files use (the repo name unless it differs), and optionally the GitHub owner (storytold unless given)
APPS = [
    ("photo",     "photocraft",    "Photo",     "Edit pictures with layers, masks and text. Opens PSD files.", "#1f4fd8", None),
    ("vector",    "vectorcraft",   "Vector",    "Logos, posters and illustrations that stay sharp at any size.", "#c8312b", None),
    ("layout",    "designcraft",   "Layout",    "Magazines, newsletters and booklets, page by page.", "#1f8a55", None),
    ("pdf",       "printcraft",    "PDF",       "Read, mark up, fill in and fix PDFs.", "#e08a12", "pdfcraft"),
    ("video",     "filmcraft",     "Video",     "Cut and edit videos on a timeline.", "#7a4fd8", None),
    ("motion",    "effectcraft",   "Motion",    "Animated titles and motion graphics.", "#d8417a", None),
    ("photos",    "lightcraft",    "Photos",    "Sort, pick and touch up a whole photo library.", "#0f8a9a", None),
    ("animate",   "anicraft",      "Animate",   "2D cartoon animation with a timeline, layers and tweens.", "#e0552b", None),
    ("ui",        "figcraft",      "UI",        "Design app and website screens, then click through them as a prototype.", "#8a3fd1", None),
    ("slides",    "deckcraft",     "Slides",    "Presentations with themes, pictures, charts and transitions.", "#d97a00", None),
    ("write",     "wordcraft",     "Write",     "A word processor for essays, letters and reports.", "#2b6cd8", None),
    ("sheets",    "gridcraft",     "Sheets",    "Spreadsheets: tables, formulas and charts.", "#1e8f4e", None),
    ("audio",     "soundcraft",    "Audio",     "Record, edit and mix music and sound.", "#c23a6b", None),
    # SK Studio: our own beat-making version of Audio, built from silocell/hwl-daw (its own web releases)
    ("studio",    "hwl-daw",       "SK Studio", "Make beats and songs: a step sequencer, piano roll and mixer, on top of Audio's editing.", "#e4572e", "sk-studio", "silocell"),
    ("cad",       "cadcraft",      "CAD",       "Technical drawings and 2D and 3D models, to measure.", "#3d5a80", None),
    ("texture",   "texturecraft",  "Texture",   "Paint colours and materials straight onto 3D models.", "#a0522d", None),
    ("materials", "materialcraft", "Materials", "Build materials like wood, metal and stone from a node graph.", "#6b7f2a", None),
    ("remix",     "craftanything", "Remix",     "Rebuild any website your way, make an app or game from a description, or see how a file works. Uses Launchpad AI.", "#0d7c86", "craft-anything"),
]

UA = {"User-Agent": "chausima-design-installer", "Accept": "application/vnd.github+json"}


TOKEN_FILE = os.environ.get("GITHUB_TOKEN_FILE", "/etc/chausima-design/github-token")


def _token():
    """A read-only GitHub token saved by github-login.sh (5,000 checks an hour instead of 60), or None."""
    try:
        t = open(TOKEN_FILE).read().strip()
        return t if re.fullmatch(r"[A-Za-z0-9_]{20,255}", t) else None
    except OSError:
        return None


def get(url, timeout=60):
    headers = dict(UA)
    if url.startswith(API + "/") and _token():      # only ever sent to GitHub's API
        headers["Authorization"] = "Bearer " + _token()
    with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=timeout) as r:
        return r.read()


def web_zip(rel):
    return next((a for a in rel.get("assets", []) if re.search(r"-web-[^/]*\.zip$", a["name"])), None)


def pick(releases, want):
    """Newest full release that has what we want, else the newest test release that has it."""
    ok = [r for r in releases if not r.get("draft") and want(r)]
    # newest first by date: GitHub can list releases in name order ("web-9" before "web-10")
    ok.sort(key=lambda r: r.get("published_at") or r.get("created_at") or "", reverse=True)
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


SNIP = re.compile(r"""["'](\.{1,2}/(?:[^"'/\s]+/)*snippets/[^"'\s]+?\.js)["']""")


def fix_app(site):
    """Make sure a browser app has every file it needs, fixing what can be fixed. Returns a list of problems.

    wasm-bindgen's glue (app/<name>-web.js) imports small helper files as ./snippets/<crate>-<hash>/inline0.js,
    relative to itself. ArtCraft's web zips put the snippets/ folder next to index.html instead of inside app/,
    so the browser gets a 404 and the app sits on "Loading..." for ever. The file is in the zip, just one
    folder too high: copy it to where the glue looks. Nothing in the app itself is changed."""
    root = os.path.realpath(site)
    have = {}
    for here, _d, files in os.walk(root):
        for f in files:
            p = os.path.join(here, f)
            have.setdefault(os.path.relpath(p, root).replace(os.sep, "/"), p)
    problems = []
    for rel_js, p in list(have.items()):
        if not rel_js.endswith(".js"):
            continue
        try:
            text = open(p, encoding="utf-8", errors="ignore").read()
        except OSError:
            continue
        here = os.path.dirname(p)
        for imp in sorted(set(SNIP.findall(text))):
            want = os.path.realpath(os.path.join(here, imp))
            if not want.startswith(root + os.sep):
                problems.append(f"{rel_js} wants a file outside the app: {imp}")
                continue
            if os.path.isfile(want):
                continue
            tail = imp[imp.index("snippets/"):]
            src = next((q for r, q in sorted(have.items()) if r == tail or r.endswith("/" + tail)), None)
            if src:
                os.makedirs(os.path.dirname(want), exist_ok=True)
                shutil.copyfile(src, want)
                print(f"    fixed: {os.path.relpath(want, root)} (copied from {os.path.relpath(src, root)})")
            else:
                problems.append(f"missing {os.path.relpath(want, root)}")
    # the app's code comes in numbered parts listed in app/parts.txt
    pt = os.path.join(root, "app", "parts.txt")
    if os.path.isfile(pt):
        for line in open(pt, encoding="utf-8", errors="ignore"):
            for word in line.split():
                if re.search(r"\.part-[a-z]+$", word) and not os.path.isfile(os.path.join(root, "app", word)):
                    problems.append(f"missing app/{word}")
    return problems


def brand_pictures(repo, tag):
    """ArtCraft's mark and logo pictures at this version (to find copies built into the app)."""
    out = []
    for f in ("artcraft-mark.png", "artcraft-mark-black.png", "artcraft-logo.png", "artcraft-logo-white.png"):
        try:
            b = get(f"{RAW}/{OWNER}/{repo}/{tag}/docs/brand/{f}", timeout=60)
            if b[:8] == b"\x89PNG\r\n\x1a\n":
                out.append(b)
        except Exception:
            pass
    return out


def app_icons(repo, tag):
    """The app's own icon PNGs at this version, from its source code: {path: bytes}."""
    tree = json.loads(get(f"{API}/repos/{OWNER}/{repo}/git/trees/{tag}?recursive=1"))
    paths = [t["path"] for t in tree.get("tree", []) if re.fullmatch(r"assets/app-icon/.+\.png", t.get("path", ""))][:40]
    out = {}
    for pth in paths:
        try:
            out[pth] = get(f"{RAW}/{OWNER}/{repo}/{tag}/{pth}")
        except Exception:
            pass
    return out


def app_icon(repo, tag, stem=None):
    """The app's own icon (its MIT/Apache artwork) as a PNG, from its source at this version, or None."""
    stem = stem or repo
    for pth in (f"assets/app-icon/hicolor/128x128/apps/ai.storyteller.{stem}.png",
                f"assets/app-icon/hicolor/256x256/apps/ai.storyteller.{stem}.png",
                f"assets/app-icon/{stem}-1024.png", f"assets/app-icon/{stem}/{stem}-1024.png"):
        try:
            b = get(f"{RAW}/{OWNER}/{repo}/{tag}/{pth}", timeout=60)
            if b[:8] == b"\x89PNG\r\n\x1a\n" and len(b) < 3_000_000:
                return b
        except Exception:
            pass
    return None


def known_release(repo, prev):
    """When GitHub's check limit (60 an hour) is used up: the release we already know about, rebuilt from
    last time's apps.json. Release downloads aren't counted against that limit, only the checks are."""
    tag = prev.get("version")          # only apps that had a browser version
    if not tag:
        return None
    ver = tag[1:] if tag.startswith("v") else tag
    base = os.environ.get("GITHUB_WEB", "https://github.com").rstrip("/") + f"/{OWNER}/{repo}/releases/download/{tag}/"
    names = [f"{repo}-web-{ver}.zip", f"{repo}-web-{tag}.zip"]
    if repo == "printcraft":
        names += [f"pdfcraft-web-{ver}.zip"]
    if repo == "craftanything":
        names += [f"craft-anything-web-{ver}.zip"]
    assets = [{"name": names[0], "browser_download_url": base + names[0], "alts": [base + n for n in names[1:]]}]
    for d in (prev.get("downloads") or {}).values():
        assets.append({"name": d["file"], "browser_download_url": d["url"], "size": d.get("mb", 0) * 1048576})
    return [{"tag_name": tag, "draft": False, "prerelease": bool(prev.get("test_release")), "assets": assets}]


def keep_or_remove(prev, folder, entry, name):
    """A new copy couldn't be installed: keep the old one only if it already has the Chausima Design name
    (under the current rules); an older copy that still shows ArtCraft's marks is taken down."""
    if prev.get("web") and prev.get("brand") == brand.VERSION and os.path.isfile(os.path.join(folder, "index.html")):
        entry.update(web=prev["web"], version=prev.get("version"), test_release=prev.get("test_release"), licences=prev.get("licences", []),
                     brand=prev.get("brand"), rebranded=prev.get("rebranded", 0), leftovers=prev.get("leftovers", []))
        print(f"  {name}: keeping {prev.get('version')}")
    elif os.path.isdir(folder):
        shutil.rmtree(folder, ignore_errors=True)
        print(f"  {name}: old copy taken down (it still had ArtCraft's name in it)")


def main(root):
    os.makedirs(os.path.join(root, "apps"), exist_ok=True)
    old = {}
    try:
        old = {a["id"]: a for a in json.load(open(os.path.join(root, "apps.json")))["apps"]}
    except Exception:
        pass
    result = []
    # The app first went up as "HWL DAW" at /apps/daw/; it's SK Studio at /apps/studio/ now
    shutil.rmtree(os.path.join(root, "apps", "daw"), ignore_errors=True)
    try:
        os.remove(os.path.join(root, "apps", "daw-icon.png"))
    except OSError:
        pass
    global OWNER
    for aid, repo, name, blurb, colour, stem, *rest in APPS:
        OWNER = rest[0] if rest else "storytold"
        entry = {"id": aid, "name": name, "blurb": blurb, "colour": colour, "repo": repo,
                 "source": f"https://github.com/{OWNER}/{repo}" if OWNER == "storytold" else None}
        prev = old.get(aid, {})
        # GitHub allows 60 checks an hour without signing in: an app that's installed, rebranded under the
        # current rules and was checked in the last 12 hours isn't checked again (FORCE_CHECK=1 to override)
        if (prev.get("web") and prev.get("brand") == brand.VERSION and time.time() - prev.get("checked", 0) < 12 * 3600
                and os.environ.get("FORCE_CHECK") != "1" and os.path.isfile(os.path.join(root, "apps", aid, "index.html"))):
            print(f"  {name}: {prev.get('version')} (checked recently)")
            if aid == "remix":
                prev["web"] = "/remix/"
            ipath = os.path.join(root, "apps", aid + "-icon.png")
            if os.path.isfile(ipath):
                brand.set_favicon(os.path.join(root, "apps", aid), f"../{aid}-icon.png")
            result.append(prev)
            continue
        try:
            rels = json.loads(get(f"{API}/repos/{OWNER}/{repo}/releases?per_page=20"))
            entry["checked"] = time.time()
        except Exception as e:
            print(f"  {name}: couldn't check for updates ({e})")
            if prev.get("web") and prev.get("brand") == brand.VERSION:
                result.append(prev)          # installed and rebranded: keep it as it is
                continue
            rels = known_release(repo, prev)
            if not rels:
                if prev:
                    if prev.get("web"):      # an old copy that still has ArtCraft's name in it
                        prev = {k: v for k, v in prev.items() if k != "web"}
                        shutil.rmtree(os.path.join(root, "apps", aid), ignore_errors=True)
                        print(f"  {name}: old copy taken down (it still had ArtCraft's name in it); run the installer again later")
                    result.append(prev)
                continue
            print(f"  {name}: using the version it had last time ({prev.get('version')}), downloaded straight from its release")
        web = pick(rels, web_zip)
        dl = pick(rels, lambda r: bool(desktop(r)))
        entry["downloads"] = desktop(dl)
        entry["downloads_version"] = dl["tag_name"] if dl else None
        folder = os.path.join(root, "apps", aid)
        if web:
            entry["version"] = web["tag_name"]
            entry["test_release"] = bool(web.get("prerelease"))
            # (a copy made under older brand rules is downloaded again and rebranded afresh)
            if prev.get("version") == web["tag_name"] and prev.get("brand") == brand.VERSION and os.path.isfile(os.path.join(folder, "index.html")):
                print(f"  {name}: {web['tag_name']} (already up to date)")
                bad = fix_app(folder)
                if bad:
                    print(f"  {name}: won't start in the browser ({'; '.join(bad[:3])})")
                    entry["broken"] = bad[:5]
                else:
                    entry["web"] = f"/apps/{aid}/"
                entry["licences"] = prev.get("licences", [])
                entry.update(brand=brand.VERSION, rebranded=prev.get("rebranded", 0), leftovers=brand.leftovers(folder))
            else:
                a = web_zip(web)
                tmp = folder + ".new"
                shutil.rmtree(tmp, ignore_errors=True)
                os.makedirs(tmp)
                try:
                    data, err = None, None
                    for url in [a["browser_download_url"]] + a.get("alts", []):
                        try:
                            data = get(url, timeout=600); break
                        except Exception as e2:
                            err = e2
                    if data is None:
                        raise err
                    site = safe_extract(data, tmp)
                    bad = fix_app(site)
                    if not bad:
                        if OWNER == "storytold":
                            n, note = brand.rebrand(site, brand_pictures(repo, web["tag_name"]))
                        else:   # our own apps carry their own names already; their required notices stay word for word
                            n, note = 1, "ok"
                        if n == 0 and note != "ok":
                            bad = [f"couldn't put the Chausima Design name in ({note})"]
                        else:
                            entry.update(brand=brand.VERSION, rebranded=n, leftovers=brand.leftovers(site))
                            if note != "ok":
                                print(f"    note: {note}")
                    entry["licences"] = []
                    for f in (("LICENSE-MIT", "LICENSE-APACHE", "LICENSE", "NOTICE") if OWNER == "storytold" else ()):
                        try:
                            text = get(f"https://raw.githubusercontent.com/{OWNER}/{repo}/{web['tag_name']}/{f}")
                            open(os.path.join(site, "_" + f + ".txt"), "wb").write(text)
                            entry["licences"].append("_" + f + ".txt")
                        except Exception:
                            pass
                    if bad:
                        shutil.rmtree(tmp, ignore_errors=True)
                        entry["broken"] = bad[:5]
                        print(f"  {name}: {web['tag_name']} downloaded, but can't be offered in the browser ({'; '.join(bad[:3])})")
                        keep_or_remove(prev, folder, entry, name)
                    else:
                        shutil.rmtree(folder + ".old", ignore_errors=True)
                        if os.path.exists(folder):
                            os.rename(folder, folder + ".old")
                        shutil.move(site, folder)
                        shutil.rmtree(tmp, ignore_errors=True)
                        shutil.rmtree(folder + ".old", ignore_errors=True)
                        entry["web"] = f"/apps/{aid}/"
                        print(f"  {name}: {web['tag_name']} installed, {entry.get('rebranded', 0)} ArtCraft names and marks replaced")
                except Exception as e:
                    shutil.rmtree(tmp, ignore_errors=True)
                    print(f"  {name}: download failed ({e})")
                    keep_or_remove(prev, folder, entry, name)
        else:
            print(f"  {name}: no browser version yet")
        # the app's own icon for its card on the page (kept until a new version brings a new one)
        tag = (web or dl or {}).get("tag_name")
        ipath = os.path.join(root, "apps", f"{aid}-icon.png")
        if tag and (prev.get("icon_version") != tag or not os.path.isfile(ipath)):
            png = app_icon(repo, tag, stem)
            if png:
                open(ipath + ".new", "wb").write(png); os.replace(ipath + ".new", ipath)
                entry["icon_version"] = tag
            elif os.path.isfile(ipath):
                entry["icon_version"] = prev.get("icon_version")
        else:
            entry["icon_version"] = prev.get("icon_version")
        if os.path.isfile(ipath):
            entry["icon"] = f"/apps/{aid}-icon.png"
            if entry.get("web"):     # the app's own icon as its tab icon
                brand.set_favicon(os.path.join(root, "apps", aid), f"../{aid}-icon.png")
        if aid == "remix":       # the full Craft Anything runs on the server (server/remix), not the small file viewer
            entry["web"] = "/remix/"; entry.pop("broken", None)
        if entry.get("web") or entry.get("downloads"):
            result.append(entry)
    for e in result:             # a way back to the list from inside every app
        if e.get("web", "").startswith("/apps/") or os.path.isfile(os.path.join(root, "apps", e.get("id", ""), "index.html")):
            brand.add_back(os.path.join(root, "apps", e["id"]))
    for e in result:             # Remix opens the full version on the server, whichever way its entry was made
        if e.get("id") == "remix":
            e["web"] = "/remix/"; e.pop("broken", None)
    if os.path.isfile(os.path.join(root, "lmms", "lmms.wasm")):   # LMMS in the browser (server/lmms), not an ArtCraft app
        result = [e for e in result if e.get("id") != "lmms"]
        lmms = {"id": "lmms", "name": "LMMS", "colour": "#28b45f", "web": "/lmms/",
                "blurb": "Make beats and songs: synths, a beat maker, piano roll and mixer. Best on a computer, in Chrome or Edge.",
                "source": "https://github.com/silocell/heh-lmms/tree/web"}
        if os.path.isfile(os.path.join(root, "lmms", "icon.png")):
            lmms["icon"] = "/lmms/icon.png"
        result.append(lmms)
    tmpj = os.path.join(root, "apps.json.new")
    json.dump({"apps": result}, open(tmpj, "w"), indent=1)
    os.replace(tmpj, os.path.join(root, "apps.json"))
    print(f"  {sum(1 for a in result if a.get('web'))} apps in the browser, {sum(1 for a in result if a.get('downloads'))} with downloads")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "/srv/chausima-design")
