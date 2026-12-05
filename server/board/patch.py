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
        s2, n = re.subn(old, new, s, flags=re.M)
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
    edit(".env.production", rf"^{key}=.*$", f"{key}={val}", regex=True)
edit(".env.production", r"^VITE_APP_FIREBASE_CONFIG='.*'$", "VITE_APP_FIREBASE_CONFIG='{}'", regex=True)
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
print("patched: own room server, Excalidraw's servers off, Board names")
