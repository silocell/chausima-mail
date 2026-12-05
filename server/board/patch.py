#!/usr/bin/env python3
"""Turn Excalidraw (MIT, https://github.com/excalidraw/excalidraw) into Board for Chausima and the Launchpad.
  python3 patch.py <excalidraw source folder>
  - live sessions use our own room server, at whichever address the board is opened on (/socket.io/ there);
  - nothing is sent to Excalidraw's own servers: their shareable-link store, AI, Google Firebase and tracking are off
    (drawing, exporting, saving to your computer and live sessions all still work; pictures pasted during a live
    session stay on the computer they were pasted on);
  - the page is called Chausima Board on chausima.com and Launchpad Board on civilinitiatives.org, and on the
    Launchpad the sign-in is kept fresh so a live session can check you're signed in.
Each change checks the original text first, so a different Excalidraw stops the install instead of half-applying.
"""
import os, re, sys
SRC = sys.argv[1]


def edit(path, old, new, regex=False):
    p = os.path.join(SRC, path)
    s = open(p, encoding="utf-8").read()
    if regex:
        s2, n = re.subn(old, new, s, flags=re.M | re.S)
        if not n:
            raise SystemExit(f"patch: {path}: pattern not found: {old[:60]!r}")
    else:
        if old not in s:
            raise SystemExit(f"patch: {path}: text not found: {old[:60]!r}")
        s2 = s.replace(old, new)
    open(p, "w", encoding="utf-8").write(s2)


edit("excalidraw-app/collab/Collab.tsx",
     "socketIOClient(import.meta.env.VITE_APP_WS_SERVER_URL, {",
     "socketIOClient(import.meta.env.VITE_APP_WS_SERVER_URL || window.location.origin, {")
for key, val in (("VITE_APP_WS_SERVER_URL", ""), ("VITE_APP_BACKEND_V2_GET_URL", ""), ("VITE_APP_BACKEND_V2_POST_URL", ""),
                 ("VITE_APP_AI_BACKEND", ""), ("VITE_APP_ENABLE_TRACKING", "false"), ("VITE_APP_PLUS_LP", ""), ("VITE_APP_PLUS_APP", "")):
    edit(".env.production", rf"^{key}=[^\n]*$", f"{key}={val}", regex=True)
edit(".env.production", r"^VITE_APP_FIREBASE_CONFIG='[^\n]*'$", "VITE_APP_FIREBASE_CONFIG='{}'", regex=True)
edit("excalidraw-app/index.html", "<title>Excalidraw Whiteboard</title>", """<title>Board</title>
    <script>
      /* Board: Chausima Board on chausima.com, Launchpad Board on civilinitiatives.org */
      (function () {
        var lp = /(^|\\.)civilinitiatives\\.org$/i.test(location.hostname);
        document.title = lp ? "Launchpad Board" : "Chausima Board";
        if (!lp) return;
        /* keep the Launchpad sign-in fresh: a live session checks it */
        function load(src, cb) { var s = document.createElement("script"); s.src = src; s.onload = cb; document.head.appendChild(s); }
        load("https://civilinitiatives.org/auth-store.js", function () {
          load("https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.117.0/dist/umd/supabase.js", function () {
            try {
              window.supabase.createClient("https://hehs-live.duckdns.org",
                "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJyb2xlIjoiYW5vbiIsImlzcyI6InN1cGFiYXNlIiwiaWF0IjoxNzkyODMyMjkwLCJleHAiOjIxMDgxOTIyOTB9.7gFhQa5RBwVtiOPLO7Qf2-aVEbkd5xgpLiN1J06Gybo",
                { auth: { persistSession: true, autoRefreshToken: true, storage: window.HEHAuth && window.HEHAuth.storage } }).auth.getSession();
            } catch (e) {}
          });
        });
      })();
    </script>""")
# ---- no Excalidraw logo, no adverts for Excalidraw+ (MIT allows changing it; the licence file stays in the source) ----
import shutil
HERE = os.path.dirname(os.path.abspath(__file__))
NAME_JS = '(/(^|\\.)civilinitiatives\\.org$/i.test(window.location.hostname) ? "Launchpad Board" : "Chausima Board")'
# welcome screen: our name instead of the Excalidraw logo, and no "Sign up" for Excalidraw+
edit("excalidraw-app/components/AppWelcomeScreen.tsx", "<WelcomeScreen.Center.Logo />",
     '<div style={{ fontSize: "2.6rem", fontWeight: 800, letterSpacing: "-0.02em", color: "var(--color-primary)", textAlign: "center" }}>{' + NAME_JS + '}</div>')
edit("excalidraw-app/components/AppWelcomeScreen.tsx",
     r"\{!isExcalidrawPlusSignedUser && \(\s*<WelcomeScreen\.Center\.MenuItemLink.*?</WelcomeScreen\.Center\.MenuItemLink>\s*\)\}", "", regex=True)
# main menu: no Excalidraw+ link, no Excalidraw's social links, no Sign up
edit("excalidraw-app/components/AppMainMenu.tsx",
     r"\s*<MainMenu\.Separator />\s*<MainMenu\.ItemLink\s+icon=\{ExcalLogo\}.*?</MainMenu\.ItemLink>\s*<MainMenu\.DefaultItems\.Socials />\s*<MainMenu\.ItemLink.*?</MainMenu\.ItemLink>", "", regex=True)
# sidebar: only the library (the comments / presentation tabs were adverts for Excalidraw+)
edit("excalidraw-app/components/AppSidebar.tsx", r"export const AppSidebar = \(\) => \{.*\Z",
     "export const AppSidebar = () => {\n  return <DefaultSidebar />;\n};\n", regex=True)
# top-right Excalidraw+ banner, and "Export to Excalidraw+" / Excalidraw's shareable-link store in the export dialog
edit("excalidraw-app/components/ExcalidrawPlusPromoBanner.tsx", r"(export const ExcalidrawPlusPromoBanner = \([^)]*\)[^=]*=>\s*)\{", r"\1{\n  return null;", regex=True)
edit("excalidraw-app/App.tsx", "              renderCustomUI: excalidrawAPI\n", "              renderCustomUI: (false as boolean) && excalidrawAPI\n")
edit("excalidraw-app/App.tsx", "              onExportToBackend,\n", "")
# the encryption shield linked to Excalidraw+'s blog
edit("excalidraw-app/components/EncryptedIcon.tsx", 'href="https://plus.excalidraw.com/blog/end-to-end-encryption"', 'href="#"')
# page: no Excalidraw+ auto-redirect, no Excalidraw descriptions / preview image / canonical address
edit("excalidraw-app/index.html", r'\s*<script>\s*// Redirect Excalidraw\+ users.*?</script>', "", regex=True)
edit("excalidraw-app/index.html", r'\s*<meta\s+(name|property)="(title|description|image|og:[a-z:_]+|twitter:[a-z:_]+)"\s+content="[^"]*"\s*/>', "", regex=True)
edit("excalidraw-app/index.html", r'\s*<link rel="canonical" href="https://excalidraw.com" />', "", regex=True)
edit("excalidraw-app/index.html", "<title>Board</title>",
     '<title>Board</title>\n    <meta name="description" content="A shared whiteboard: draw together, live. Developed by Chausima, HWL Systems." />')
edit("excalidraw-app/index.html", '<h1 class="visually-hidden">Excalidraw</h1>', '<h1 class="visually-hidden">Board</h1>')
# installable app name and icons
edit("excalidraw-app/vite.config.mts", 'short_name: "Excalidraw",', 'short_name: "Board",')
edit("excalidraw-app/vite.config.mts", 'name: "Excalidraw",', 'name: "Board",')
for f in os.listdir(os.path.join(HERE, "icons")):
    shutil.copy(os.path.join(HERE, "icons", f), os.path.join(SRC, "public", f))
for f in ("sidebar-comments-promo-dark.jpg", "sidebar-comments-promo-light.jpg", "sidebar-presentation-promo-dark.jpg", "sidebar-presentation-promo-light.jpg"):
    p = os.path.join(SRC, "public", f)
    if os.path.exists(p):
        os.remove(p)
print("patched: own room server, Excalidraw's servers off, Board names, no Excalidraw logo or adverts")
