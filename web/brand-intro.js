/* The intro animation was removed (12 Dec 2026): pages open straight away. This stays so pages that call
   BrandIntro.play(...) keep working; it just calls onDone, if given. */
window.BrandIntro = { play: function (kind, opts) { if (opts && typeof opts.onDone === "function") setTimeout(opts.onDone, 0); } };
