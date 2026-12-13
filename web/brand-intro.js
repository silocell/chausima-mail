/* Chausima / HWL intro: the logo settles in, the name rises beside it, then the whole screen lifts away like a
   curtain. About 1.6 seconds. Only for people who aren't signed in (each page decides that before calling it),
   once per visit, skipped by a tap, a click or any key, and never shown to people whose device asks for less motion.
   Usage:  BrandIntro.play("home" | "site" | "chausima" | "hwl", { onDone })   */
(function () {
  "use strict";
  var C_MARK = '<svg viewBox="0 0 48 48" aria-hidden="true"><rect width="48" height="48" rx="11" fill="#E0432E"/><path fill="none" stroke="#fff" stroke-width="6" d="M33.2 15.6A12.5 12.5 0 1 0 33.2 32.4"/><rect x="29.5" y="20.5" width="7" height="7" rx="1.6" fill="#fff"/></svg>';
  var H_MARK = '<svg viewBox="0 0 48 48" aria-hidden="true"><rect width="48" height="48" rx="11" fill="#3554D1"/><path fill="#fff" stroke="#fff" stroke-width="2" stroke-linejoin="round" fill-rule="evenodd" d="M24 7 34 17V40L24 33.5 14 40V17ZM24 17.8a4 4 0 1 0 0 8 4 4 0 1 0 0-8Z"/></svg>';
  var SCENES = {
    home:     { mark: C_MARK, name: "Chausima", sub: "", accent: "#E0432E" },
    site:     { mark: C_MARK, name: "Chausima", sub: "Systems", accent: "#E0432E" },
    chausima: { mark: C_MARK, name: "Chausima", sub: "Mail", accent: "#E0432E" },
    hwl:      { mark: H_MARK, name: "Homework", sub: "Launchpad", accent: "#3554D1" }
  };
  var CSS =
    ".bi{position:fixed;inset:0;z-index:2147483000;display:grid;place-items:center;background:var(--bi-bg);color:var(--bi-ink);" +
    "font-family:Inter,ui-sans-serif,system-ui,-apple-system,'Segoe UI',Roboto,sans-serif;cursor:pointer;will-change:transform;" +
    "--bi-bg:#FFFFFF;--bi-ink:#111113;--bi-soft:#6E6E73}" +
    "@media (prefers-color-scheme:dark){.bi{--bi-bg:#0C0C0E;--bi-ink:#F5F5F7;--bi-soft:#9A9AA0}}" +
    ".bi-row{display:flex;align-items:center;gap:clamp(14px,2.2vw,22px)}" +
    ".bi-mark{width:clamp(56px,9vw,84px);height:clamp(56px,9vw,84px);flex:none;filter:drop-shadow(0 10px 24px rgba(0,0,0,.14))}" +
    ".bi-mark svg{width:100%;height:100%;display:block}" +
    ".bi-text{overflow:hidden;line-height:1.05;padding:.08em 0}" +
    ".bi-name{display:block;font-weight:700;letter-spacing:-.035em;font-size:clamp(34px,6.4vw,64px)}" +
    ".bi-sub{display:block;font-weight:500;letter-spacing:-.01em;color:var(--bi-soft);font-size:clamp(17px,2.6vw,26px);margin-top:.12em}" +
    ".bi-bar{position:absolute;left:50%;bottom:clamp(36px,8vh,72px);width:120px;height:3px;margin-left:-60px;border-radius:3px;background:rgba(127,127,127,.18);overflow:hidden}" +
    ".bi-bar i{display:block;height:100%;width:100%;transform-origin:left;transform:scaleX(0);background:var(--bi-accent)}";

  var playing = false;
  function play(kind, opts) {
    opts = opts || {};
    var done = function () { if (typeof opts.onDone === "function") opts.onDone(); };
    var sc = SCENES[kind] || SCENES.home, key = "bi.seen." + kind;
    var calm = window.matchMedia && matchMedia("(prefers-reduced-motion: reduce)").matches;
    var seen = false; try { seen = sessionStorage.getItem(key) === "1"; } catch (e) {}
    if (playing || seen || calm || !document.body || !Element.prototype.animate) { setTimeout(done, 0); return; }
    try { sessionStorage.setItem(key, "1"); } catch (e) {}
    playing = true;

    var style = document.createElement("style"); style.textContent = CSS; document.head.appendChild(style);
    var el = document.createElement("div");
    el.className = "bi"; el.setAttribute("role", "presentation"); el.style.setProperty("--bi-accent", sc.accent);
    el.innerHTML = '<div class="bi-row"><div class="bi-mark">' + sc.mark + '</div><div class="bi-text"><span class="bi-name"></span>' +
      (sc.sub ? '<span class="bi-sub"></span>' : "") + '</div></div><div class="bi-bar"><i></i></div>';
    el.querySelector(".bi-name").textContent = sc.name;
    if (sc.sub) el.querySelector(".bi-sub").textContent = sc.sub;
    document.body.appendChild(el);
    var oldOverflow = document.documentElement.style.overflow; document.documentElement.style.overflow = "hidden";

    var EASE = "cubic-bezier(.2,.8,.2,1)", anims = [];
    var mark = el.querySelector(".bi-mark"), name = el.querySelector(".bi-name"), sub = el.querySelector(".bi-sub"), bar = el.querySelector(".bi-bar i");
    anims.push(mark.animate([{ opacity: 0, transform: "scale(.6) rotate(-8deg)" }, { opacity: 1, transform: "scale(1.04) rotate(0)", offset: .7 }, { opacity: 1, transform: "scale(1)" }],
      { duration: 620, easing: EASE, fill: "both" }));
    anims.push(name.animate([{ transform: "translateY(110%)" }, { transform: "translateY(0)" }], { duration: 560, delay: 220, easing: EASE, fill: "both" }));
    if (sub) anims.push(sub.animate([{ opacity: 0, transform: "translateY(40%)" }, { opacity: 1, transform: "translateY(0)" }], { duration: 480, delay: 420, easing: EASE, fill: "both" }));
    anims.push(bar.animate([{ transform: "scaleX(0)" }, { transform: "scaleX(1)" }], { duration: 1050, easing: "cubic-bezier(.4,0,.2,1)", fill: "both" }));

    var finished = false;
    function finish() {
      if (finished) return; finished = true;
      removeEventListener("keydown", finish, true);
      var lift = el.animate([{ transform: "translateY(0)" }, { transform: "translateY(-100%)" }], { duration: 520, easing: "cubic-bezier(.7,0,.2,1)", fill: "forwards" });
      lift.onfinish = function () {
        el.remove(); style.remove(); document.documentElement.style.overflow = oldOverflow; playing = false; done();
      };
    }
    var timer = setTimeout(finish, 1150);
    el.addEventListener("pointerdown", function () { clearTimeout(timer); finish(); });
    addEventListener("keydown", finish, true);
  }
  window.BrandIntro = { play: play };
})();
