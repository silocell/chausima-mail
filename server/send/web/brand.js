/* Send: one site, two names. Chausima Send on chausima.com (anyone can send), Launchpad Send on
   civilinitiatives.org (sending needs a Launchpad account; opening a link doesn't). On the Launchpad this keeps the
   sign-in fresh, so the server can check who is sending (it records who and when, never what: it can't read it). */
(function () {
  "use strict";
  var lp = /(^|\.)civilinitiatives\.org$/i.test(location.hostname);
  var name = lp ? "Launchpad Send" : "Chausima Send";
  function names() {
    document.querySelectorAll("[data-send-name]").forEach(function (e) { e.textContent = name; });
    document.title = document.title.replace(/^Send\b/, name).replace(/1time\.io/g, name);
    var note = document.querySelector("[data-send-note]");
    if (note) note.textContent = lp
      ? "Transfers are kept for 1½ days. Passwords and messages last for the views and days you choose. Sending needs a Launchpad account, and who sends is recorded (never what)."
      : "Transfers are kept for 1½ days. Passwords and messages last for the views and days you choose.";
  }
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", names); else names();
  if (!lp) return;

  var SUPABASE_URL = "https://hehs-live.duckdns.org";
  var SUPABASE_KEY = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJyb2xlIjoiYW5vbiIsImlzcyI6InN1cGFiYXNlIiwiaWF0IjoxNzkyODMyMjkwLCJleHAiOjIxMDgxOTIyOTB9.7gFhQa5RBwVtiOPLO7Qf2-aVEbkd5xgpLiN1J06Gybo";
  function load(src) {
    return new Promise(function (ok, no) { var s = document.createElement("script"); s.src = src; s.onload = ok; s.onerror = no; document.head.appendChild(s); });
  }
  function banner(signedIn) {
    var main = document.querySelector("main") || document.body;
    if (!main || document.querySelector(".chz-signin")) return;
    var isOpening = /^\/(v|f|r)\//.test(location.pathname);
    if (signedIn || isOpening) return;
    var d = document.createElement("div");
    d.className = "chz-signin";
    d.appendChild(document.createTextNode("To send something, sign in on the Homework Launchpad first, then come back. Opening a link someone sent you doesn’t need an account. "));
    var a = document.createElement("a"); a.href = "https://civilinitiatives.org/"; a.textContent = "Sign in on the Launchpad";
    d.appendChild(a);
    main.insertBefore(d, main.firstChild);
  }
  load("/chz/auth-store.js").then(function () { return load("/chz/supabase.js"); }).then(function () {
    var sb = window.supabase.createClient(SUPABASE_URL, SUPABASE_KEY, { auth: { persistSession: true, autoRefreshToken: true, storage: window.HEHAuth && window.HEHAuth.storage } });
    return sb.auth.getSession().then(function (r) {
      var ok = !!(r && r.data && r.data.session);
      if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", function () { banner(ok); }); else banner(ok);
    });
  }).catch(function () { banner(false); });
})();
