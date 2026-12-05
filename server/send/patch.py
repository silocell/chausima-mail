#!/usr/bin/env python3
"""Turn 1time.io (MIT, https://github.com/shingrus/1time.io) into Send for Chausima and the Launchpad.
Run on a fresh copy of the source:  python3 patch.py <source folder> <our files folder>

What changes:
  - files ("transfers") up to 1 GB, kept for 1 and a half days (36 hours), opened up to 10 times;
  - passwords and other text: kept for the number of views and days the sender picks (as before: 1-10 views, up to 30 days);
  - the server refuses new files when the disk is getting full or Send already holds 30 GB;
  - Send's name and colours (Chausima Send on chausima.com, Launchpad Send on civilinitiatives.org), and on the
    Launchpad the sign-in is kept fresh so the server can check who is sending;
  - the security policy also allows the Launchpad sign-in service (for keeping that sign-in fresh).
The encryption is untouched: everything is still encrypted in the browser and the server can't read it.
Every change checks the original text is there first, so a newer 1time.io that's different stops the install
instead of half-applying.
"""
import os, re, shutil, sys

SRC, OURS = sys.argv[1], sys.argv[2]


def edit(path, pairs, regex=False):
    p = os.path.join(SRC, path)
    s = open(p, encoding="utf-8").read()
    for old, new in pairs:
        if regex:
            s2, n = re.subn(old, new, s, flags=re.S)
            if n == 0:
                raise SystemExit(f"patch: {path}: pattern not found: {old[:60]!r}")
            s = s2
        else:
            if old not in s:
                raise SystemExit(f"patch: {path}: text not found: {old[:60]!r}")
            s = s.replace(old, new)
    open(p, "w", encoding="utf-8").write(s)


FILE_SECONDS = 129600            # 1 and a half days

# ---- server ----
edit("backend/handlers.go", [
    ("maxFileSize        = 250*1024*1024 - fileUploadOverheadBytes",
     "maxFileSize        = 1024*1024*1024 - fileUploadOverheadBytes // Send: 1 GB"),
    ("""func parseFileLifetime(durationStr, viewsStr string) (duration int, views int) {
	duration = defaultDuration
	if d, err := strconv.Atoi(durationStr); err == nil && d > 0 && d <= maxDuration {
		duration = d
	}""", f"""// Send: files (transfers) are kept for 1 and a half days.
const maxFileDuration = {FILE_SECONDS}

func parseFileLifetime(durationStr, viewsStr string) (duration int, views int) {{
	duration = maxFileDuration
	if d, err := strconv.Atoi(durationStr); err == nil && d > 0 && d < maxFileDuration {{
		duration = d
	}}"""),
    ("""	duration, err := strconv.Atoi(durationStr)
	if err != nil || duration < 1 || duration > maxDuration {
		return 0, 0, false
	}""", """	duration, err := strconv.Atoi(durationStr)
	if err != nil || duration < 1 || duration > maxDuration {
		return 0, 0, false
	}
	if duration > maxFileDuration {
		duration = maxFileDuration
	}"""),
    ("""func apiSaveSecretFile(r *http.Request) (responseCode int, response []byte) {
	if r.URL.Query().Has("u") {
		return apiSaveFileChunk(r)
	}
""", """func apiSaveSecretFile(r *http.Request) (responseCode int, response []byte) {
	if sendStorageFull() {
		return http.StatusInsufficientStorage, []byte(`{"status":"error","reason":"Send is full right now. Try again later."}`)
	}
	if r.URL.Query().Has("u") {
		return apiSaveFileChunk(r)
	}
"""),
])
shutil.copy(os.path.join(OURS, "send_storage.go"), os.path.join(SRC, "backend", "send_storage.go"))

# ---- web: limits ----
edit("frontend/src/lib/util.js", [
    ("maxFileSizeBytes: 250 * 1024 * 1024 - 64 * 1024,", "maxFileSizeBytes: 1024 * 1024 * 1024 - 64 * 1024, // Send: 1 GB"),
    ("""    {value: 259200, label: '3 days'},""", f"""    {{value: {FILE_SECONDS}, label: '1½ days'}},
    {{value: 259200, label: '3 days'}},"""),
])
edit("frontend/src/components/ShareOptions.astro", [
    ("const durations = isRequest ? SHARE_DURATION_OPTIONS.filter(({value}) => value <= 604800) : SHARE_DURATION_OPTIONS;",
     f"""// Send: transfers (files) are kept 1 and a half days; passwords and text for the views and days you pick
const durations = isFile ? SHARE_DURATION_OPTIONS.filter(({{value}}) => value === {FILE_SECONDS})
    : SHARE_DURATION_OPTIONS.filter(({{value}}) => value !== {FILE_SECONDS} && (!isRequest || value <= 604800));
const defaultDuration = isFile ? {FILE_SECONDS} : Constants.defaultDurationSeconds;"""),
    ("<option value={value} selected={value === Constants.defaultDurationSeconds}>{t.durations[value]}</option>",
     "<option value={value} selected={value === defaultDuration}>{t.durations[value]}</option>"),
])
# the other languages' labels (the self-hosted build is English, but keep the build happy everywhere)
edit("frontend/src/lib/i18n.ts" if os.path.exists(os.path.join(SRC, "frontend/src/lib/i18n.ts")) else "frontend/src/lib/i18n.js",
     [(r"durations: \{3600: ", f"durations: {{{FILE_SECONDS}: '1½', 3600: ")], regex=True)

# ---- web: name, colours, credit ----
edit("frontend/src/lib/siteConfig.js", [
    ("export const selfHostedTitle = '1time.io — One-time secret';",
     "export const selfHostedTitle = 'Send — one-time links and file transfers';"),
])
edit("frontend/src/components/Header.astro", [
    (r'(<a href="/my-secrets/">My Secrets</a>\s*\{!selfHosted && <a href="/developers/">API</a>\}\s*)<a\s+class="app-nav-icon"\s+href="https://github.com/shingrus/1time".*?</a>', r'\1'),
], regex=True)
edit("frontend/src/components/Header.astro", [
    ('<span class="app-logo-text">1time<span>io</span></span>', '<span class="app-logo-text" data-send-name>Send</span>'),
])
edit("frontend/src/components/Footer.astro", [
    ("""    <p class="app-footer-text">&copy; 2026 <a href="https://1time.io" rel="noreferrer">1time.io</a></p>""",
     """    <p class="app-footer-text"><strong>Developed by Chausima, HWL Systems</strong></p>
    <p class="app-footer-text" data-send-note></p>
    <p class="app-footer-text">Based on <a href="https://github.com/shingrus/1time.io" rel="noreferrer">1time.io</a> (MIT licence). Everything is encrypted in your browser: the server can't read what you send.</p>"""),
])
layout = os.path.join(SRC, "frontend/src/layouts/BaseLayout.astro")
s = open(layout, encoding="utf-8").read()
if "</head>" not in s:
    raise SystemExit("patch: BaseLayout.astro has no </head>")
s = s.replace("</head>", '    <link rel="stylesheet" href="/chz/brand.css">\n    <script is:inline src="/chz/brand.js" defer></script>\n</head>', 1)
open(layout, "w", encoding="utf-8").write(s)
os.makedirs(os.path.join(SRC, "frontend/public/chz"), exist_ok=True)
for f in ("brand.css", "brand.js", "auth-store.js"):
    shutil.copy(os.path.join(OURS, "web", f), os.path.join(SRC, "frontend/public/chz", f))

# keep our files in the self-hosted build (it deletes everything not on its allowlist)
edit("frontend/scripts/prune-selfhosted.mjs", [("    '_astro',\n", "    '_astro',\n    'chz',\n")])

# the Launchpad sign-in library is served from Send itself (the security policy only allows Send's own scripts)
edit("Dockerfile.web", [
    ("COPY frontend/ ./\nRUN npm run build",
     "COPY frontend/ ./\nRUN npm install --no-save --no-audit --no-fund @supabase/supabase-js@2.117.0 \\\n && cp node_modules/@supabase/supabase-js/dist/umd/supabase.js public/chz/supabase.js\nRUN npm run build"),
])
# ...and keeping that sign-in fresh talks to the Launchpad's sign-in service
for f in ("docker/nginx/snippets/security-headers-sensitive.conf", "docker/nginx/snippets/security-headers.conf"):
    p = os.path.join(SRC, f)
    t = open(p, encoding="utf-8").read()
    if "connect-src 'self'" in t:
        open(p, "w", encoding="utf-8").write(t.replace("connect-src 'self'", "connect-src 'self' https://hehs-live.duckdns.org"))
print("patched: 1 GB transfers kept 1.5 days, storage limit, Send name and colours")
