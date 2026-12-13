/* HWL Systems lockdown screen. Shared by every site (spliced into brand-intro.js) and by the server's own lock page.
   Locked: the whole site is replaced by a "Critical security error" screen. To get in, type LOGIN (no box shows), then your
   lockdown passphrase and Enter. That keeps a cookie for one hour, so you can debug. Free and open source (GPL-3.0-or-later). */
var HwlLock = (function () {
  "use strict";
  var API = /(^|\.)duckdns\.org$/.test(location.hostname) ? location.origin + "/hwl-lock" : "https://auth.chausima.com/hwl-lock", CK = "hwl_unlock", ROOTS = ["chausima.com", "civilinitiatives.org"];
  function root() { var h = location.hostname; for (var i = 0; i < ROOTS.length; i++) if (h === ROOTS[i] || h.slice(-ROOTS[i].length - 1) === "." + ROOTS[i]) return ROOTS[i]; return ""; }
  function token() { var m = document.cookie.match(new RegExp("(?:^|; )" + CK + "=([^;]*)")); return m ? m[1] : ""; }
  function setTok(t, max) { document.cookie = CK + "=" + t + "; Max-Age=" + max + "; Path=/; " + (root() ? "Domain=" + root() + "; " : "") + "Secure; SameSite=Lax"; }
  function clearTok() { setTok("", 0); }
  function lsGet() { try { return JSON.parse(localStorage.getItem("hwl.lock") || "null"); } catch (e) { return null; } }
  function lsSet(v) { try { if (v) localStorage.setItem("hwl.lock", JSON.stringify(v)); else localStorage.removeItem("hwl.lock"); } catch (e) {} }

  /* ask the server: { locked, unlocked, left } or null if it can't be reached */
  function state(cb) {
    var done = false, ctl = window.AbortController ? new AbortController() : null;
    var t = setTimeout(function () { if (ctl) ctl.abort(); fin(null); }, 4000);
    function fin(v) { if (done) return; done = true; clearTimeout(t); cb(v); }
    try {
      fetch(API + "/state.json", { cache: "no-store", headers: token() ? { "X-Hwl-Token": token() } : {}, signal: ctl ? ctl.signal : undefined })
        .then(function (r) { return r.ok ? r.json() : null; }).then(fin, function () { fin(null); });
    } catch (e) { fin(null); }
  }
  /* decide once: callback(true) means "show the lock screen". If the server can't be reached, a lockdown seen in the last 6 hours stays on. */
  function check(cb) {
    state(function (s) {
      if (s) { lsSet(s.locked ? { at: Date.now() } : null); return cb(!!s.locked && !s.unlocked, s); }
      var old = lsGet(); cb(!!(old && Date.now() - old.at < 6 * 3600 * 1000), null);
    });
  }

  var shown = false;
  function show() {
    if (shown || !document.body) { if (!document.body) document.addEventListener("DOMContentLoaded", show); return; }
    shown = true;
    var st = document.createElement("style");
    st.textContent = ".hl{position:fixed;inset:0;z-index:2147483600;background:#0a0a0c;color:#f5f5f7;overflow:auto;font-family:Inter,ui-sans-serif,system-ui,-apple-system,'Segoe UI',Roboto,sans-serif;-webkit-user-select:none;user-select:none}" +
      ".hl-in{max-width:760px;margin:0 auto;padding:clamp(32px,10vh,110px) 24px 60px}.hl-tag{display:inline-block;font-weight:700;font-size:13px;letter-spacing:.14em;color:#ff6a55;border:1px solid #5a2219;border-radius:999px;padding:6px 14px}" +
      ".hl h1{font-size:clamp(38px,8vw,76px);line-height:1;letter-spacing:-.04em;margin:22px 0 14px;color:#fff;-webkit-tap-highlight-color:transparent}.hl p{color:#a0a0a8;font-size:clamp(16px,2.2vw,19px);line-height:1.5;margin:0 0 10px;max-width:60ch}" +
      ".hl ul{list-style:none;margin:30px 0 0;padding:0;border-top:1px solid #222228}.hl li{display:flex;justify-content:space-between;align-items:center;padding:13px 0;border-bottom:1px solid #222228;font-size:16px}" +
      ".hl li b{font-weight:500;color:#d8d8de}.hl li span{color:#ff6a55;font-weight:600;font-size:14px}.hl li span:before{content:'';display:inline-block;width:8px;height:8px;border-radius:50%;background:#ff4a33;margin-right:9px}" +
      ".hl small{display:block;margin-top:26px;color:#5f5f68;font-size:13px}.hl input{position:fixed;left:0;top:0;width:1px;height:1px;opacity:0;border:0;padding:0;font-size:16px}" +
      ".hl-box{display:none;margin-top:34px;max-width:420px}.hl-box.on{display:block}.hl-box input{position:static;opacity:1;width:100%;height:auto;padding:14px 16px;border:1px solid #3a3a42;border-radius:12px;background:#141418;color:#fff;font-size:17px;-webkit-user-select:text;user-select:text;outline:none}.hl-box input:focus{border-color:#ff6a55}.hl-box small{margin-top:8px;color:#6f6f78}.hl.no .hl-box input{border-color:#ff4a33}.hl.no h1{animation:hlno .3s}@keyframes hlno{30%{opacity:.35}}" +
      ".hlpill{position:fixed;left:12px;bottom:12px;z-index:2147483500;background:#111113;color:#f5f5f7;border:1px solid #333;border-radius:999px;padding:8px 14px;font:600 13px Inter,system-ui,sans-serif;cursor:pointer;opacity:.92}";
    document.head.appendChild(st);
    var o = document.createElement("div"); o.className = "hl"; o.setAttribute("role", "alert");
    var rows = ["Websites", "Accounts and sign-in", "Mail", "Homework Launchpad", "Chausima Search", "Files and Suite", "AI services"];
    o.innerHTML = '<div class="hl-in"><span class="hl-tag">CRITICAL SECURITY ERROR</span><h1>Critical security error</h1>' +
      '<p>A critical security error was detected. As a precaution, all HWL Systems and Chausima Systems have been shut down while it is investigated.</p>' +
      '<p>Please check back later. Nothing you do on this page is needed.</p><div class="hl-box"><input class="hl-pass" type="password" placeholder="Passphrase" autocomplete="off" autocapitalize="off" autocorrect="off" spellcheck="false"><small>Press Enter to sign in. Esc to close.</small></div><ul>' +
      rows.map(function (r) { return "<li><b>" + r + "</b><span>Shut down</span></li>"; }).join("") + '</ul><small>Error code HWL-SEC-LOCK</small></div>' +
      '<input type="text" autocomplete="off" autocapitalize="off" autocorrect="off" spellcheck="false" aria-hidden="true" tabindex="-1">';
    document.body.appendChild(o);
    document.documentElement.style.overflow = "hidden";
    var inp = o.querySelector("input:not(.hl-pass)"), box = o.querySelector(".hl-box"), pin = o.querySelector(".hl-pass"), h1 = o.querySelector("h1"), buf = "", pw = "", phase = 0, taps = [], busy = false;
    function feed(s) { if (busy) return; buf = (buf + s).slice(-5).toUpperCase(); if (buf === "LOGIN") { buf = ""; openBox(); } }
    function openBox() { box.className = "hl-box on"; pin.value = ""; setTimeout(function () { try { pin.focus(); } catch (e) {} }, 30); }
    function closeBox() { box.className = "hl-box"; pin.value = ""; buf = ""; try { inp.focus(); } catch (e) {} }
    function reset(bad) { buf = ""; if (bad) { o.classList.remove("no"); void o.offsetWidth; o.classList.add("no"); pin.value = ""; try { pin.focus(); } catch (e) {} } }
    /* the cookie only covers this domain, so go through the other one (chausima.com <-> civilinitiatives.org) and come back */
    function hop(tok) {
      var other = root() === "chausima.com" ? "https://send.civilinitiatives.org" : root() === "civilinitiatives.org" ? "https://auth.chausima.com" : "";
      if (!other) return location.reload();
      var f = document.createElement("form"); f.method = "POST"; f.action = other + "/hwl-lock/sync"; f.style.display = "none";
      [["t", tok], ["next", location.href]].forEach(function (p) { var i = document.createElement("input"); i.type = "hidden"; i.name = p[0]; i.value = p[1]; f.appendChild(i); });
      document.body.appendChild(f); f.submit();
    }
    function submit() {
      var p = pin.value; if (!p || busy) return;
      busy = true;
      fetch(API + "/unlock", { method: "POST", headers: { Authorization: "Bearer " + p }, cache: "no-store" })
        .then(function (r) { return r.json().catch(function () { return {}; }); })
        .then(function (j) { busy = false; if (j && j.token) { setTok(j.token, j.max || 3600); hop(j.token); } else reset(true); }, function () { busy = false; reset(true); });
    }
    pin.addEventListener("keydown", function (e) { if (e.key === "Enter") { e.preventDefault(); submit(); } else if (e.key === "Escape") closeBox(); e.stopPropagation(); });
    inp.addEventListener("input", function () { var v = inp.value; inp.value = ""; if (v) feed(v); });
    inp.addEventListener("keydown", function (e) { if (e.key === "Backspace") buf = buf.slice(0, -1); else if (e.key === "Escape") buf = ""; });
    document.addEventListener("keydown", function () { if (document.activeElement !== inp && document.activeElement !== pin) inp.focus(); }, true);
    h1.addEventListener("click", function () { var n = Date.now(); taps.push(n); taps = taps.filter(function (t) { return n - t < 3000; }); if (taps.length >= 5) { taps = []; inp.focus(); } });
    try { inp.focus(); } catch (e) {}
  }

  /* while unlocked (the one-hour cookie), a small pill says so and lets you end it early */
  function pill(left) {
    if (!document.body || document.querySelector(".hlpill")) return;
    var b = document.createElement("div"); b.className = "hlpill";
    function t() { var m = Math.max(0, Math.round(left / 60)); b.textContent = "Lockdown debug access: " + m + " min left. Tap to end"; }
    t(); b.onclick = function () { clearTok(); location.reload(); };
    var st = document.createElement("style"); st.textContent = ".hlpill{position:fixed;left:12px;bottom:12px;z-index:2147483500;background:#111113;color:#f5f5f7;border:1px solid #333;border-radius:999px;padding:8px 14px;font:600 13px Inter,system-ui,sans-serif;cursor:pointer;opacity:.92}";
    document.head.appendChild(st); document.body.appendChild(b);
  }
  return { check: check, show: show, pill: pill, state: state };
})();
