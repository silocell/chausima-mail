"""Chausima Design: put the Chausima logo where an app shows its own icon. Nothing else changes.

ArtCraft's apps carry their icon (and nothing else of ArtCraft's) as PNG pictures built into the
app's WebAssembly. This finds each of those pictures - matched byte for byte against the icons in
the app's own source code at the same version - and writes the Chausima logo in its place, as a
valid PNG padded to exactly the same length (with a PNG text chunk, which every decoder skips), so
nothing else in the app moves. The app is then packed again the way ArtCraft packs it (gzip, cut
into parts, listed in parts.txt) under new part names so browsers don't keep the old ones.

If anything doesn't match (no icon found, logo too big, an unexpected layout), the app is left
exactly as released - which ArtCraft's licence allows. Only the standard library is used.
"""
import glob, gzip, json, os, re, struct, zlib

HERE = os.path.dirname(os.path.abspath(__file__))
LOGOS = os.environ.get("CHZ_LOGO_DIR", os.path.join(HERE, "logo"))


def png_size(b):
    if b[:8] != b"\x89PNG\r\n\x1a\n" or b[12:16] != b"IHDR":
        return None
    return struct.unpack(">II", b[16:24])


def padded(png, length):
    """`png` made exactly `length` bytes long with a tEXt chunk before IEND (None if it can't be)."""
    extra = length - len(png)
    if extra == 0:
        return png
    if extra < 12 + 8 or not png.endswith(b"IEND\xaeB`\x82"):
        return None
    data = b"Comment\x00" + b" " * (extra - 12 - 8)
    chunk = struct.pack(">I", len(data)) + b"tEXt" + data + struct.pack(">I", zlib.crc32(b"tEXt" + data) & 0xffffffff)
    out = png[:-12] + chunk + png[-12:]
    assert len(out) == length
    return out


def our_logo(w, h):
    if w != h:
        return None
    p = os.path.join(LOGOS, f"chausima-{w}.png")
    return open(p, "rb").read() if os.path.isfile(p) else None


def rebrand(site, icon_files, favicon_href="../../chausima.svg"):
    """site: the unpacked app folder (index.html, app/parts.txt, app/*.part-*).
    icon_files: {path: bytes} of the app's own icon PNGs at this version.
    Returns (pictures swapped, note)."""
    parts_txt = os.path.join(site, "app", "parts.txt")
    if not os.path.isfile(parts_txt):
        return 0, "no parts.txt"
    lines = [l.strip() for l in open(parts_txt) if l.strip()]
    marker, names = lines[0], lines[1:]
    if not re.fullmatch(r"[a-z]+-parts 1", marker) or not names or not all(re.fullmatch(r"[\w.-]+\.part-[a-z]+", n) for n in names):
        return 0, "unexpected parts.txt"
    paths = [os.path.join(site, "app", n) for n in names]
    blob = b"".join(open(p, "rb").read() for p in paths)
    try:
        wasm = gzip.decompress(blob)
    except OSError:
        return 0, "parts aren't gzip"
    if wasm[:4] != b"\x00asm":
        return 0, "not WebAssembly"

    swapped = 0
    for path, orig in icon_files.items():
        if len(orig) < 200 or orig not in wasm:
            continue
        size = png_size(orig)
        new = our_logo(*size) if size else None
        new = padded(new, len(orig)) if new else None
        if not new:
            continue
        swapped += wasm.count(orig)
        wasm = wasm.replace(orig, new)
    if not swapped:
        return 0, "no icon found inside the app"

    # pack it again like ArtCraft does, under new names
    part_bytes = max(os.path.getsize(p) for p in paths)
    packed = gzip.compress(wasm, compresslevel=9, mtime=0)
    stem = re.sub(r"\.part-[a-z]+$", "", names[0]) + "-chz"
    letters = [a + b for a in "abcdefghijklmnopqrstuvwxyz" for b in "abcdefghijklmnopqrstuvwxyz"]
    new_names = []
    for i in range(0, len(packed), part_bytes):
        n = f"{stem}.part-{letters[len(new_names)]}"
        open(os.path.join(site, "app", n), "wb").write(packed[i:i + part_bytes])
        new_names.append(n)
    open(parts_txt + ".new", "w").write(marker + "\n" + "\n".join(new_names) + "\n")
    os.replace(parts_txt + ".new", parts_txt)
    for p in paths:
        os.remove(p)

    # loose copies of the icon in the site (if any), and the tab icon
    for f in glob.glob(os.path.join(site, "**", "*.png"), recursive=True):
        b = open(f, "rb").read()
        if b in icon_files.values():
            size = png_size(b)
            new = our_logo(*size) if size else None
            if new:
                open(f, "wb").write(new); swapped += 1
    idx = os.path.join(site, "index.html")
    html = open(idx, encoding="utf-8").read()
    if 'rel="icon"' not in html:
        html = html.replace("</head>", f'  <link rel="icon" href="{favicon_href}" type="image/svg+xml">\n</head>', 1)
        open(idx, "w", encoding="utf-8").write(html)
    return swapped, "ok"
