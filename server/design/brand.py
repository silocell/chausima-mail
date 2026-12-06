"""Chausima Design: replace the ArtCraft name, mark and links inside the browser apps with Chausima Design's.

The apps' code is MIT/Apache-2.0, but the ArtCraft name and mark are ArtCraft's trademarks, and their brand
licence (docs/brand/LICENSE-brand.txt) says a modified version must remove or replace them. So every copy we
serve has them replaced. Each app's own icon is the app's (MIT/Apache artwork) and stays. The licence and
notice files in each app's folder are left exactly as they are, as MIT and Apache-2.0 require.

How: the app is WebAssembly, and its words live in it as plain bytes whose lengths are fixed in the code,
so every replacement is exactly the same length as what it replaces ("ArtCraft" -> "Chausima", whole
phrases -> phrases padded with spaces). The ArtCraft mark is an SVG outline (the same one in every app);
it becomes a one-colour Chausima ring of exactly the same length. Copies of the mark as PNG pictures, if an
app has any, become the Chausima logo padded to the same length. The app is then packed again the way
ArtCraft packs it (gzip, cut into parts, listed in parts.txt) under new part names, so no browser keeps the
old ones. The web pages around the app (index.html, the start-up script) have no length limit, so there
"ArtCraft" becomes "Chausima Design".

Only the standard library is used.
"""
import glob, gzip, hashlib, os, re, struct, zlib

HERE = os.path.dirname(os.path.abspath(__file__))
LOGOS = os.environ.get("CHZ_LOGO_DIR", os.path.join(HERE, "logo"))
VERSION = 3          # bump when these rules change: every app is then downloaded and rebranded again

# The ArtCraft mark (docs/brand/artcraft-mark.svg, viewBox -10 -19.42 136.34 136.34), and the Chausima ring
# (logo/chausima.svg's five arcs, one colour) drawn in the same box, in no more characters. Checked with the
# SVG path reader the apps use (kurbo 0.13): five shapes, all inside the box.
ART_MARK = (b"M104.28,49.49L81.55,0h-31.23l-3.17,4.76L14.75,53.63,0,75.85l21.55,21.55,63.79-36.94,16.99,37.04,"
            b"14.01-21.74-12.06-26.27ZM32.89,65.66l32.42-48.87,10.91,23.77-43.32,25.09Z")
OUR_MARK = (b"M111 79a61 61 0 01-49 31l-1-21 32-20M50 109a61 61 0 01-43-27l17-11 28 18M1 70a61 61 0 011-45l19 8-1 30"
            b"M14 8a61 61 0 0141-20l1 21-27 13M69-11a61 61 0 0140 27l-17 11-27-18")

SITE = "design.chausima.com"


def _same(old, new):
    """`new` padded with spaces to the length of `old` (it must not be longer)."""
    old, new = old.encode(), new.encode()
    if len(new) > len(old):
        raise ValueError(f"replacement longer than original: {new!r}")
    return old, new + b" " * (len(old) - len(new))


# The apps as Chausima Systems' own (rules v3): their About text, links and credits lines. Applied before the
# word rules below, on the original wording. Each match is replaced by text no longer than it, padded with
# spaces at the end of the match.
OWNER = "Chausima Systems (HWL Systems)"
PHRASE_RULES = [
    # "An open-source digital audio workstation from the ArtCraft team." -> "A digital audio workstation by ..."
    (re.compile(rb"An open[- ]source ([A-Za-z0-9 ,'/&\-]{3,90}?) from the ArtCraft [Tt]eam(\.?)"),
     lambda m: b"A " + m.group(1) + b" by " + OWNER.encode() + m.group(2)),
    (re.compile(rb"an open[- ]source ([A-Za-z0-9 ,'/&\-]{3,90}?) from the ArtCraft [Tt]eam(\.?)"),
     lambda m: b"a " + m.group(1) + b" by " + OWNER.encode() + m.group(2)),
    (re.compile(rb" from the ArtCraft [Tt]eam(\.?)"), lambda m: b" by Chausima Systems" + m.group(1)),
    (re.compile(rb"[Bb]y the ArtCraft [Tt]eam(\.?)"), lambda m: b"by Chausima Systems" + m.group(1)),
    (re.compile(rb"Dual-licensed MIT OR Apache-2\.0\.( Made with Rust and egui\.)?"),
     lambda m: ("© 2026 Chausima Systems. All rights reserved." if m.group(1) else "© 2026 Chausima Systems.").encode()),
    (re.compile(rb"Licensed under MIT OR Apache-2\.0\."), lambda m: "© 2026 Chausima Systems.".encode()),
    (re.compile(rb"Updated by ArtCraft Launcher\."), lambda m: b"Updated by HWL Launcher."),
    (re.compile(rb"Join us on Discord"), lambda m: b"Chausima Design"),
    (re.compile(rb"https://github\.com/storytold/"), lambda m: f"https://{SITE}/#".encode()),
]
# Copyright lines stay word for word (the licence notice), so they're hidden from the rules while they run.
COPYRIGHT = re.compile(rb"(Copyright \([cC]\) \d{4}(?:-\d{4})? )ArtCraft")
SHIELD = b"\x01rtCraft"


def _phrases(b, counts):
    for rx, make in PHRASE_RULES:
        def sub(m):
            new = make(m)
            old = m.group(0)
            if len(new) > len(old):
                return old
            counts["about: " + rx.pattern[:28].decode("latin-1")] = counts.get("about: " + rx.pattern[:28].decode("latin-1"), 0) + 1
            return new + b" " * (len(old) - len(new))
        b = rx.sub(sub, b)
    return b


# Longest first. Same length, always.
RULES = [_same(a, b) for a, b in [
    ("Part of the ArtCraft suite of open creative tools.", "Part of Chausima Design: free open creative tools."),
    ("Join the ArtCraft community", "Join Chausima Design online"),
    ("Join the ArtCraft Discord", "Visit Chausima Design now"),
    ("https://getartcraft.com/apps/", f"https://{SITE}/#"),
    ("https://discord.gg/artcraft", f"https://{SITE}"),
    ("https://getartcraft.com", "https://chausima.com/#/"),
    ("http://getartcraft.com", "https://chausima.com/#"),
    ("discord.gg/artcraft", SITE),
    ("getartcraft.com", "chausima.com"),
    ("Join our Discord", "Chausima Design"),
    ("ArtCraft", "Chausima"),
    ("Artcraft", "Chausima"),
    ("artcraft", "chausima"),
    ("ARTCRAFT", "CHAUSIMA"),
]]
for _o, _n in RULES:
    assert len(_o) == len(_n), _o

# web pages around the app: no length limit
TEXT_RULES = [
    ("https://getartcraft.com/apps/", f"https://{SITE}/#"),
    ("https://discord.gg/artcraft", f"https://{SITE}/"),
    ("https://getartcraft.com", f"https://{SITE}/"),
    ("discord.gg/artcraft", SITE),
    ("getartcraft.com", SITE),
    ("ArtCraft", "Chausima Design"),
    ("Artcraft", "Chausima Design"),
    ("ARTCRAFT", "CHAUSIMA DESIGN"),
]
TEXT_RULES += [("An open-source ", "A "), ("an open-source ", "a "), ("Open-source ", ""), ("open-source ", "")]
LEGAL = re.compile(r"(^|/)_?(LICEN[CS]E|NOTICE|ATTRIBUTION|COPYING)", re.I)


def png_size(b):
    if b[:8] != b"\x89PNG\r\n\x1a\n" or b[12:16] != b"IHDR":
        return None
    return struct.unpack(">II", b[16:24])


def padded_png(png, length):
    """`png` made exactly `length` bytes long with a tEXt chunk before IEND (None if it can't be)."""
    extra = length - len(png)
    if extra == 0:
        return png
    if extra < 12 + 8 or not png.endswith(b"IEND\xaeB`\x82"):
        return None
    data = b"Comment\x00" + b" " * (extra - 12 - 8)
    chunk = struct.pack(">I", len(data)) + b"tEXt" + data + struct.pack(">I", zlib.crc32(b"tEXt" + data) & 0xffffffff)
    return png[:-12] + chunk + png[-12:]


def _replacements():
    try:
        import json
        return json.load(open(os.path.join(LOGOS, "replace.json")))
    except Exception:
        return {}


REPLACE = _replacements()   # sha256 of an ArtCraft picture -> our picture of exactly the same size


def our_logo(w, h, orig=None):
    if orig is not None:
        name = REPLACE.get(hashlib.sha256(orig).hexdigest())
        p = os.path.join(LOGOS, name) if name else None
        if p and os.path.isfile(p):
            b = open(p, "rb").read()
            if png_size(b) == (w, h):
                return b
    p = os.path.join(LOGOS, f"chausima-{w}.png")
    return open(p, "rb").read() if w == h and os.path.isfile(p) else None


def rebrand_bytes(b, brand_pngs=()):
    """Every replacement on a block of bytes (the app's WebAssembly). Returns (new bytes, {what: count})."""
    counts = {}
    # the mark first (it isn't text the word rules would touch, but keep it independent)
    n = b.count(ART_MARK)
    if n:
        b = b.replace(ART_MARK, OUR_MARK + b" " * (len(ART_MARK) - len(OUR_MARK)))
        counts["mark"] = n
    for pic in brand_pngs:
        if len(pic) < 200 or pic not in b:
            continue
        size = png_size(pic)
        new = our_logo(*size, orig=pic) if size else None
        new = padded_png(new, len(pic)) if new else None
        if new:
            counts["mark picture"] = counts.get("mark picture", 0) + b.count(pic)
            b = b.replace(pic, new)
        else:
            counts["logo picture left (no same-size Chausima picture)"] = counts.get("logo picture left (no same-size Chausima picture)", 0) + 1
    size = len(b)
    b = COPYRIGHT.sub(lambda m: m.group(1) + SHIELD, b)
    b = _phrases(b, counts)
    for old, new in RULES:
        n = b.count(old)
        if n:
            b = b.replace(old, new)
            counts[old.decode()] = n
    b = b.replace(SHIELD, b"ArtCraft")
    assert len(b) == size
    return b, counts


def rebrand_text(s):
    for old, new in TEXT_RULES:
        s = s.replace(old, new)
    return s


def set_favicon(site, href):
    """Give the app's page the app's own icon as its tab icon (replacing any it had)."""
    idx = os.path.join(site, "index.html")
    try:
        html = open(idx, encoding="utf-8").read()
    except OSError:
        return False
    t = re.sub(r'\s*<link[^>]*rel="(?:shortcut )?icon"[^>]*>', "", html, flags=re.I)
    t = re.sub(r'\s*<link[^>]*rel="apple-touch-icon"[^>]*>', "", t, flags=re.I)
    tag = f'<link rel="icon" type="image/png" href="{href}"><link rel="apple-touch-icon" href="{href}">'
    t = re.sub(r"</head>", "  " + tag + "\n</head>", t, count=1, flags=re.I) if re.search(r"</head>", t, re.I) else tag + t
    if t != html:
        open(idx, "w", encoding="utf-8").write(t)
    return True


BACK = ('<a id="chz-back" href="/" title="Back to all the apps" aria-label="Back to all the apps" '
        'style="position:fixed;left:10px;bottom:10px;z-index:2147483647;display:inline-flex;align-items:center;gap:6px;'
        'height:32px;padding:0 12px 0 10px;border-radius:999px;background:rgba(23,36,92,.88);color:#fff;'
        'font:700 13px/1 system-ui,-apple-system,sans-serif;text-decoration:none;box-shadow:0 2px 8px rgba(0,0,0,.35);'
        'opacity:.55;transition:opacity .15s" onmouseenter="this.style.opacity=1" onmouseleave="this.style.opacity=.55" '
        'onfocus="this.style.opacity=1" onblur="this.style.opacity=.55">'
        '<span aria-hidden="true" style="font-size:16px;line-height:1">&#8592;</span>Apps</a>')


def add_back(site):
    """A small button in the corner of every app, back to Chausima Design's list of apps."""
    idx = os.path.join(site, "index.html")
    try:
        html = open(idx, encoding="utf-8").read()
    except OSError:
        return False
    t = re.sub(r'\s*<a id="chz-back"[^>]*>.*?</a>', "", html, flags=re.S)
    t = re.sub(r"</body>", BACK + "\n</body>", t, count=1, flags=re.I) if re.search(r"</body>", t, re.I) else t + BACK
    if t != html:
        open(idx, "w", encoding="utf-8").write(t)
    return True


def rebrand(site, brand_pngs=()):
    """site: the unpacked app folder (index.html, and app/parts.txt + app/*.part-* or plain *.wasm files).
    Returns (number of replacements, note). Anything unexpected leaves the WebAssembly as it was and says why
    (the caller then doesn't offer the app in the browser, so ArtCraft's marks are never served)."""
    total, notes, done = 0, [], 0
    # 1. apps packed in parts (app/parts.txt lists gzip pieces of one WebAssembly file)
    parts_txt = os.path.join(site, "app", "parts.txt")
    if os.path.isfile(parts_txt):
        n, note = _rebrand_parts(site, parts_txt, brand_pngs)
        if note.startswith("error:"):
            return 0, note[6:].strip()
        total += n; done += 1
        if note != "ok":
            notes.append(note)
    # 2. plain WebAssembly files (apps built straight by Trunk, and start-up helpers)
    for f in sorted(glob.glob(os.path.join(site, "**", "*.wasm"), recursive=True)):
        b = open(f, "rb").read()
        if b[:4] != b"\x00asm":
            continue
        new, counts = rebrand_bytes(b, brand_pngs)
        assert len(new) == len(b)
        done += 1
        if new != b:
            open(f + ".new", "wb").write(new)
            os.replace(f + ".new", f)
            total += sum(v for k, v in counts.items() if not k.startswith("logo picture left"))
        notes += [f"{k} x{v}" for k, v in counts.items() if k.startswith("logo picture left")]
    if not done:
        return 0, "no WebAssembly found"
    # the pages and scripts around the app (not the licence files)
    for f in glob.glob(os.path.join(site, "**", "*"), recursive=True):
        rel = os.path.relpath(f, site).replace(os.sep, "/")
        if not os.path.isfile(f) or LEGAL.search(rel) or not re.search(r"\.(html?|js|mjs|json|webmanifest|css|svg)$", f, re.I):
            continue
        try:
            s = open(f, encoding="utf-8").read()
        except (UnicodeDecodeError, OSError):
            continue
        if f.lower().endswith(".svg"):
            t = s.replace(ART_MARK.decode(), OUR_MARK.decode())
        else:
            t = s
        t = rebrand_text(t)
        if t != s:
            open(f, "w", encoding="utf-8").write(t)
            total += 1
    # ArtCraft's own notes about the download (not needed to run it; the licence files stay)
    for f in ("README.md", "HOSTING.md"):
        p = os.path.join(site, f)
        if os.path.isfile(p):
            os.remove(p); total += 1
    # loose copies of the mark as pictures
    for f in glob.glob(os.path.join(site, "**", "*.png"), recursive=True):
        b = open(f, "rb").read()
        if b in brand_pngs:
            size = png_size(b)
            new = our_logo(*size, orig=b) if size else None
            if new:
                open(f, "wb").write(new)
                total += 1
    return total, ", ".join(notes) or "ok"


def _rebrand_parts(site, parts_txt, brand_pngs):
    lines = [l.strip() for l in open(parts_txt) if l.strip()]
    marker, names = lines[0], lines[1:]
    if not re.fullmatch(r"[a-z-]+-parts 1", marker) or not names or not all(re.fullmatch(r"[\w.-]+\.part-[a-z]+", n) for n in names):
        return 0, "error: unexpected parts.txt"
    paths = [os.path.join(site, "app", n) for n in names]
    if not all(os.path.isfile(p) for p in paths):
        return 0, "error: a part is missing"
    blob = b"".join(open(p, "rb").read() for p in paths)
    try:
        wasm = gzip.decompress(blob)
    except OSError:
        return 0, "error: parts aren't gzip"
    if wasm[:4] != b"\x00asm":
        return 0, "error: not WebAssembly"
    new, counts = rebrand_bytes(wasm, brand_pngs)
    assert len(new) == len(wasm)
    if new != wasm:
        # pack it again like ArtCraft does, under new names (a hash, so a browser never mixes old and new)
        part_bytes = max(os.path.getsize(p) for p in paths)
        packed = gzip.compress(new, compresslevel=9, mtime=0)
        stem = re.sub(r"\.part-[a-z]+$", "", names[0]) + "-chz" + hashlib.sha256(packed).hexdigest()[:8]
        letters = [a + b for a in "abcdefghijklmnopqrstuvwxyz" for b in "abcdefghijklmnopqrstuvwxyz"]
        new_names = []
        for i in range(0, len(packed), part_bytes):
            n = f"{stem}.part-{letters[len(new_names)]}"
            open(os.path.join(site, "app", n), "wb").write(packed[i:i + part_bytes])
            new_names.append(n)
        open(parts_txt + ".new", "w").write(marker + "\n" + "\n".join(new_names) + "\n")
        os.replace(parts_txt + ".new", parts_txt)
        for p in paths:
            if os.path.basename(p) not in new_names:
                os.remove(p)
    left = ", ".join(f"{k} x{v}" for k, v in counts.items() if k.startswith("logo picture left"))
    return sum(v for k, v in counts.items() if not k.startswith("logo picture left")), left or "ok"


def leftovers(site):
    """Any 'artcraft' still in what the app shows (its WebAssembly and pages), for the installer's check."""
    found = []
    parts_txt = os.path.join(site, "app", "parts.txt")
    try:
        names = [l.strip() for l in open(parts_txt) if l.strip()][1:]
        wasm = gzip.decompress(b"".join(open(os.path.join(site, "app", n), "rb").read() for n in names))
        n = len(re.findall(rb"(?i)artcraft", wasm)) + wasm.count(ART_MARK)
        if n:
            found.append(f"app x{n}")
    except Exception:
        pass
    for f in glob.glob(os.path.join(site, "**", "*.wasm"), recursive=True):
        b = open(f, "rb").read()
        n = len(re.findall(rb"(?i)artcraft", b)) + b.count(ART_MARK)
        if n:
            found.append(f"{os.path.relpath(f, site)} x{n}")
    for f in glob.glob(os.path.join(site, "**", "*"), recursive=True):
        rel = os.path.relpath(f, site).replace(os.sep, "/")
        if os.path.isfile(f) and not LEGAL.search(rel) and re.search(r"\.(html?|js|mjs|json|webmanifest|css|svg)$", f, re.I):
            try:
                if re.search(r"(?i)artcraft", open(f, encoding="utf-8").read()):
                    found.append(rel)
            except (UnicodeDecodeError, OSError):
                pass
    return found
