// =====================================================================
// profile - your picture, the shop (shop.civilinitiatives.org),
// Launchpad Pounds and achievements.
//
// The picture: a character (an emoji, or one of the DiceBear styles with
// its own hair, eyes, clothes...), a background, pattern, frame, hat,
// sticker, name colour, a dashboard theme and a tag (a label next to
// your name in the chat and on the board).
//
// Every part is an item in catalog.ts (built by shop-build/gen.mjs).
// An item is free, or costs Level Up points (cost), or Launchpad Pounds
// (pounds), or only comes from an achievement (ach). Some are limited
// (stock: only that many copies ever) and some are rotating (only on sale
// in the weeks they're featured). Rarity: common, rare, epic, legendary,
// mythic - plus "unique" (only:"owner", the Launchpad's owner, never sold)
// and "staff" (only:"helper": every helper has them while they're a helper;
// they go again when that stops, because it's checked every time).
//
// Pounds: a trigger counts right answers into pound_days; 20 right in a
// subject = 1 Pound, at most 2 per subject and 5 a day. Achievements pay
// out once. pounds_ledger holds it all; the balance is its sum.
//
//   {action:"get"}                -> everything the shop and dashboard need
//   {action:"pounds", had}        -> {pounds, gained, today}  (cheap, for the games)
//   {action:"stats"}              -> {total, owners:{id:n}, sold:{id:n}}
//   {action:"use", item}          -> get   (equip something free or owned)
//   {action:"outfit", look}       -> get   (equip a whole look at once)
//   {action:"buy", item}          -> get   (pay, then equip; a special-day tag is free on its day)
//   {action:"stocks"}             -> the Stock Market: prices, charts, news, your shares
//   {action:"stockTrade", sym, shares} -> buy (+) or sell (-) shares at today's price
//   {action:"looks", ids}         -> {looks:{id:look}}  other people's pictures and tags for the
//                                    chat and board - only what's drawn, never emails
//   {action:"savings"}            -> your savings account (1% a week, up to 100p a week)
//   {action:"saveMove", amount}   -> put pence in (+) or take them out (-)
//   {action:"richList"}           -> the 10 richest players (pence + savings + shares) and where you are
//   {action:"advent"}             -> the advent calendar (1-24 December): which doors you've opened
//   {action:"adventOpen"}         -> open today's door
//   {action:"saveMovePounds", amount} -> put Launchpad Pounds in savings (+) or take them out (-)
//   {action:"stockTrade", sym, shares, cur:"pounds"} -> shares bought/sold with Pounds (price = pence price / 40)
//   {action:"bank"}               -> the bank: credit score, card, bills, loan, reminders, statement
//   {action:"bankPay", id, amount?} -> pay a bill (all, or part) from your pence
//   {action:"bankLoan", amount, weeks} -> borrow pence for 1-4 weeks at 10% a week
//   {action:"bankNotice"}         -> just the reminders (for the Launchpad's sign-in check)
//   {action:"buy", item, card:true} -> buy with the card (the pence part)
// The bank (bank.sql): a bill that's overdue gives 2 grace days with no spending; after them it is
// collected - pence, savings, Pounds, then items rarest first. Done here, on any visit.
// =====================================================================
import { createClient } from "jsr:@supabase/supabase-js@2";
import CATALOG from "./catalog.ts";
import { BY_SYM, dividends, market, priceOf } from "./stocks.ts";

type Item = { id: string; part: string; name: string; v: string; rarity: string; cost: number;
  pounds?: number; ach?: string; stock?: number; rotating?: boolean; style?: string; opt?: string; art?: string; only?: string; gift?: string;
  days?: string[]; when?: string; c?: string };
const ITEMS: Item[] = CATALOG.items;
const BY_ID = new Map(ITEMS.map((i) => [i.id, i]));
const STYLES: string[] = Object.keys(CATALOG.styles);
const DEFAULTS: Record<string, { parts: Record<string, string>; colors: Record<string, string> }> = CATALOG.defaults;

const OWNER = "shivkforindia@gmail.com";   // keep equal to ADMIN_EMAILS in admin
// Usernames are the part of the email before the @, except where set here.
const USERNAMES: Record<string, string> = { [OWNER]: "shivk" };
const username = (email: string) => USERNAMES[email.toLowerCase()] ?? email.split("@")[0];
const SIMPLE = ["bg", "pattern", "face", "frame", "hat", "sticker", "name", "theme", "tag", "card"];
const START: Record<string, string> = { bg: "bg-sky", pattern: "pt-none", face: "f-letter", frame: "fr-none", hat: "h-none",
  sticker: "st-none", name: "nc-plain", theme: "th-none", tag: "tg-none", card: "cd-classic" };

// Pounds: 20 right answers in a subject = 1, at most 2 per subject, 5 a day.
const PER_POUND = 20, SUBJECT_CAP = 2, DAY_CAP = 5;

// Achievements: each pays out once. stat = a field of pound_stats() (or "achievements").
const ACH = [
  { id: "lu-50",    name: "Level Up learner",  says: "Get 50 right in Level Up",               stat: "lu_right",     need: 50,   reward: 5 },
  { id: "lu-500",   name: "Level Up legend",   says: "Get 500 right in Level Up",              stat: "lu_right",     need: 500,  reward: 25 },
  { id: "dr-3",     name: "Dragon keeper",     says: "Have 3 dragons in Word Dragons",         stat: "dragons",      need: 3,    reward: 5 },
  { id: "dr-win",   name: "Dragon champion",   says: "Win 5 dragon battles",                   stat: "dr_wins",      need: 5,    reward: 10 },
  { id: "tt-20",    name: "Card collector",    says: "Collect 20 Times Table Tycoon cards",    stat: "tt_cards",     need: 20,   reward: 5 },
  { id: "tt-shiny", name: "Shiny!",            says: "Own a shiny Times Table Tycoon card",    stat: "tt_shiny",     need: 1,    reward: 10 },
  { id: "geo-5",    name: "Explorer",          says: "Master 5 topics in Map Quest",           stat: "geo_mastered", need: 5,    reward: 5 },
  { id: "his-30",   name: "Historian",         says: "Get 30 right in Battle Stories",         stat: "his_right",    need: 30,   reward: 5 },
  { id: "cards-50", name: "Card sharp",        says: "Review 50 flash cards",                  stat: "card_reviews", need: 50,   reward: 5 },
  { id: "all-4",    name: "All-rounder",       says: "Get answers right in 4 different subjects", stat: "subjects",  need: 4,    reward: 10 },
  { id: "big-1000", name: "Big brain",         says: "Get 1,000 answers right in all",         stat: "total_right",  need: 1000, reward: 20 },
  { id: "days-5",   name: "Regular",           says: "Earn Pounds on 5 different days",        stat: "pound_days",   need: 5,    reward: 10 },
  { id: "stk-1",    name: "Shareholder",       says: "Buy your first shares on the Stock Market", stat: "shares_bought", need: 1,  reward: 3 },
  { id: "stk-win",  name: "Smart trader",      says: "Sell shares for a profit 3 times",       stat: "profit_sells", need: 3,    reward: 10 },
  { id: "div-1",    name: "Money for nothing", says: "Get paid a dividend on your shares",     stat: "dividends",    need: 1,    reward: 5 },
  { id: "save-4",   name: "Saver",             says: "Earn interest on your savings 4 times",  stat: "interest",     need: 4,    reward: 10 },
  { id: "fair-5",   name: "Fair trader",       says: "Make 5 fair trades with other players",  stat: "fair_trades",  need: 5,    reward: 10 },
  { id: "ach-6",    name: "Hall of fame",      says: "Complete 6 other achievements",          stat: "achievements", need: 6,    reward: 15 },
];

// ---------- the weekly shop ----------
// Every week (Monday to Sunday, London time): the rotating (mythic) items
// take turns, 3 a week, plus 4 legendary and 5 epic picks at 25% off.
// Same for everyone, all week.
// Midnight at the start of a London day, as an ISO time (moves with the clocks).
function londonMidnight(day: string) {
  const prev = new Date(Date.parse(day + "T12:00:00Z") - 86400000).toISOString().slice(0, 10);
  for (const iso of [day + "T00:00:00Z", prev + "T23:00:00Z"]) { const t = new Date(iso); if (londonDay(t) === day && londonDay(new Date(t.getTime() - 1)) !== day) return t.toISOString(); }
  return new Date(day + "T00:00:00Z").toISOString();
}
const londonDay = (d = new Date()) => new Intl.DateTimeFormat("en-CA", { timeZone: "Europe/London" }).format(d);
// The Monday that starts this London week, as YYYY-MM-DD.
function weekOf(d = new Date()) {
  const day = londonDay(d), t = Date.parse(day + "T12:00:00Z");
  const dow = (new Date(t).getUTCDay() + 6) % 7;            // Monday = 0
  return new Date(t - dow * 86400000).toISOString().slice(0, 10);
}
function seeded(seed: string) {
  let h = 2166136261; for (const c of seed) { h ^= c.charCodeAt(0); h = Math.imul(h, 16777619); }
  return () => { h ^= h << 13; h ^= h >>> 17; h ^= h << 5; return (h >>> 0) / 4294967296; };
}
/* The order the rare items come round in: shuffled once with a fixed
   seed, so it's the same for everyone and never repeats an item until
   all of them have had their week. */
let VAULT: Item[] | null = null;
function vaultOrder() {
  if (VAULT) return VAULT;
  const rnd = seeded("vault-order");
  const list = ITEMS.filter((i) => i.rotating && (BASE_STOCK.get(i.id) ?? 9) <= 3).sort((a, b) => a.id.localeCompare(b.id));
  for (let i = list.length - 1; i > 0; i--) { const j = Math.floor(rnd() * (i + 1)); [list[i], list[j]] = [list[j], list[i]]; }
  return (VAULT = list);
}
/* Today's deals: four ordinary shop items a day (rare, epic or legendary,
   never limited), 25% off, the same for everyone all day (London time). */
function daily(day: string, weekIds: Set<string>) {
  const rnd = seeded("day:" + day);
  const pool = ITEMS.filter((i) => (i.cost || i.pounds) && !i.stock && !i.ach && !i.only && !i.gift && !i.days &&
    ["rare", "epic", "legendary"].includes(i.rarity) && !weekIds.has(i.id));
  // three from the shop's own things (tags, frames, backgrounds...), one character part
  const things = pool.filter((i) => i.part !== "char"), parts = pool.filter((i) => i.part === "char");
  const out: Item[] = [];
  while (things.length && out.length < 3) out.push(things.splice(Math.floor(rnd() * things.length), 1)[0]);
  if (parts.length) out.push(parts[Math.floor(rnd() * parts.length)]);
  return out.map((i) => i.id);
}
function featured(week: string) {
  const rnd = seeded("shop:" + week);
  const pickN = (pool: Item[], n: number) => {
    const p = pool.slice(), out: Item[] = [];
    while (p.length && out.length < n) out.push(p.splice(Math.floor(rnd() * p.length), 1)[0]);
    return out;
  };
  /* Limited items (all rotating). Those with 5 copies: three a week in
     turn. The really rare ones (1, 2 or 3 copies - over a thousand of
     them): two a week at most, in a fixed shuffled order, so each one
     comes round only once in a long while. */
  const weekNo = Math.floor(Date.parse(week + "T12:00:00Z") / (7 * 86400000));
  const rare = (i: Item) => (BASE_STOCK.get(i.id) ?? 9) <= 3;
  const rot = ITEMS.filter((i) => i.rotating && !rare(i));
  const myth = rot.length ? [0, 1, 2].map((k) => rot[(weekNo * 3 + k) % rot.length]) : [];
  const vault = vaultOrder();
  if (vault.length) myth.push(vault[(weekNo * 2) % vault.length], vault[(weekNo * 2 + 1) % vault.length]);
  const leg = pickN(ITEMS.filter((i) => i.rarity === "legendary" && !i.ach && !i.rotating && (i.pounds || i.cost)), 4);
  const epic = pickN(ITEMS.filter((i) => i.rarity === "epic" && !i.ach && (i.pounds || i.cost)), 5);
  const ids = [...new Set([...myth, ...leg, ...epic].map((i) => i.id))];
  const sale = new Set([...leg, ...epic].map((i) => i.id));
  return { ids, sale };
}
// What something costs: pence (Level Up), Launchpad Pounds, or both.
function price(it: Item, sale: Set<string>) {
  const off = sale.has(it.id) ? 0.75 : 1;
  return { pence: it.cost ? Math.max(1, Math.round(it.cost * off)) : 0, pounds: it.pounds ? Math.max(1, Math.round(it.pounds * off)) : 0 };
}
// Things you can swap with other people: anything bought. Not achievement
// rewards, special-day items, owner/helper items or free starters.
/* Honours can be traded and sold - except Own photo, which is a permission, not a thing. */
const tradeable = (it: Item | undefined) => !!it && !it.only && !it.ach && !it.days && (!it.gift || (it.gift === "honour" && it.id !== "gh-photo")) && !isFree(it);
const isFree = (it: Item) => !it.cost && !it.pounds && !it.ach && !it.only && !it.days && !it.gift;
// A special-day item can be claimed (free) only on its day, London time:
// "MM-DD" every year, or "YYYY-MM-DD" just that once.
const dayOk = (it: Item, day = londonDay()) => !!it.days && it.days.some((d) => d === day || d === day.slice(5));

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, "content-type": "application/json" } });

let countsCache: { at: number; data: unknown } = { at: 0, data: null };
let rolesCache: { at: number; roles: Map<string, string> } = { at: 0, roles: new Map() };
let peopleCache: { at: number; list: { id: string; name: string }[] } = { at: 0, list: [] };
let ownerId = "";
let richCache: { at: number; rows: { id: string; worth: number; pence: number; saved: number; shares: number }[] } = { at: 0, rows: [] };
/* The founder can change how many copies of a limited item may exist
   (shop_stock.cap, 1 to 5). Read at most once a minute and laid over the
   catalogue's own numbers. */
const BASE_STOCK = new Map(ITEMS.filter((i) => i.stock).map((i) => [i.id, i.stock!]));
let capsAt = 0;
/* The founder's schedule: items queued for a day or a week (shop_queue). */
let queueCache: { at: number; rows: { kind: string; slot: string; item: string }[] } = { at: 0, rows: [] };
// deno-lint-ignore no-explicit-any
async function queued(db: any) {
  if (Date.now() - queueCache.at < 60_000) return queueCache.rows;
  const from = new Date(Date.now() - 8 * 86400000).toISOString().slice(0, 10);
  const { data, error } = await db.from("shop_queue").select("kind,slot,item").gte("slot", from);
  if (!error) queueCache = { at: Date.now(), rows: ((data ?? []) as { kind: string; slot: string; item: string }[]).filter((r) => BY_ID.has(r.item)) };
  return queueCache.rows;
}
// deno-lint-ignore no-explicit-any
async function applyCaps(db: any) {
  if (Date.now() - capsAt < 60_000) return;
  const { data, error } = await db.from("shop_stock").select("item,cap");
  if (error) return;
  const caps = new Map(((data ?? []) as { item: string; cap: number | null }[]).filter((r) => r.cap).map((r) => [r.item, r.cap!]));
  for (const it of ITEMS) if (it.stock || caps.has(it.id)) it.stock = caps.get(it.id) ?? BASE_STOCK.get(it.id);
  capsAt = Date.now();
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "POST only." }, 405);
  const auth = req.headers.get("Authorization") ?? "";
  if (!auth.startsWith("Bearer ")) return json({ error: "Not signed in." }, 401);

  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
  const { data: u } = await db.auth.getUser(auth.slice(7));
  const uid = u?.user?.id;
  if (!uid) return json({ error: "Not signed in." }, 401);
  const me = (u!.user!.email ?? "").toLowerCase();
  const isOwner = me === OWNER;
  /* Test accounts (app store reviewers) stay apart from pupils. */
  const { data: sbIds } = await db.rpc("sandboxed_ids");
  const sandboxIds = new Set(((sbIds ?? []) as unknown[]).map((x) =>
    typeof x === "string" ? x : String(Object.values((x ?? {}) as Record<string, unknown>)[0] ?? "")));
  const iAmSandboxed = sandboxIds.has(uid);
  // Helpers are whoever is on the helpers list right now.
  let isHelper = false;
  if (!isOwner) {
    const { data: hp } = await db.from("helpers").select("email").ilike("email", me.replace(/[%_\\]/g, "\\$&")).limit(1);
    isHelper = !!(hp && hp.length);
  }
  const mayHave = (it: Item) => !it.only || (it.only === "owner" ? isOwner : (isHelper || isOwner));

  let body: Record<string, unknown> = {};
  try { body = await req.json(); } catch { /* empty */ }
  await applyCaps(db);

  // ---------------- Pounds ----------------
  async function syncDays() {
    const since = new Date(Date.now() - 14 * 86400_000).toISOString().slice(0, 10);
    const { data: rows } = await db.from("pound_days").select("day,subject,correct").eq("user_id", uid).gte("day", since);
    const byDay = new Map<string, { subject: string; correct: number }[]>();
    for (const r of (rows ?? []) as { day: string; subject: string; correct: number }[]) {
      if (!byDay.has(r.day)) byDay.set(r.day, []);
      byDay.get(r.day)!.push(r);
    }
    const up: { user_id: string; key: string; amount: number }[] = [];
    for (const [day, subs] of byDay) {
      let left = DAY_CAP;
      for (const r of subs.sort((a, b) => a.subject.localeCompare(b.subject))) {
        const amt = Math.min(SUBJECT_CAP, Math.floor(r.correct / PER_POUND), left);
        left -= amt;
        if (amt > 0) up.push({ user_id: uid!, key: `day:${day}:${r.subject}`, amount: amt });
      }
    }
    // (28 Oct) Pounds no longer come from "every 20 right answers": each right
    // answer has a small lucky chance instead (learn_pence in the database),
    // and achievements are the guaranteed way. Rows already paid are kept.
    void up;
    return (byDay.get(londonDay()) ?? []).map((r) => ({ subject: r.subject, correct: r.correct,
      pounds: Math.min(SUBJECT_CAP, Math.floor(r.correct / PER_POUND)) }));
  }
  async function syncAchievements() {
    const { data: st, error } = await db.rpc("pound_stats", { u: uid });
    if (error || !st) { console.error("pound_stats", error?.message); return []; }
    const stats = { ...(st as Record<string, number>) };
    stats.achievements = ACH.filter((a) => a.stat !== "achievements" && (stats[a.stat] ?? 0) >= a.need).length;
    const won = ACH.filter((a) => (stats[a.stat] ?? 0) >= a.need);
    if (won.length) {
      const { error: e2 } = await db.from("pounds_ledger").upsert(
        won.map((a) => ({ user_id: uid!, key: `ach:${a.id}`, amount: a.reward })),
        { onConflict: "user_id,key", ignoreDuplicates: true });
      if (e2) console.error("pounds ach", e2.message);
    }
    return ACH.map((a) => ({ id: a.id, name: a.name, says: a.says, reward: a.reward, need: a.need,
      have: Math.min(a.need, stats[a.stat] ?? 0), done: (stats[a.stat] ?? 0) >= a.need,
      unlocks: ITEMS.filter((s) => s.ach === a.id).map((s) => s.name) }));
  }
  async function balance() {
    const { data } = await db.from("pounds_ledger").select("amount").eq("user_id", uid);
    return ((data ?? []) as { amount: number }[]).reduce((n, r) => n + r.amount, 0);
  }

  // ---------------- the look ----------------
  // Anything not free and not owned is quietly put back to the default,
  // so a look can never show something that wasn't earned.
  function clean(saved: Record<string, unknown>, has: (it: Item) => boolean, photoOk = false) {
    const look: Record<string, unknown> = { ...START };
    for (const part of SIMPLE) {
      const it = BY_ID.get(String(saved[part] ?? ""));
      if (it && it.part === part && has(it)) look[part] = it.id;
    }
    const style = String(saved.style ?? "emoji");
    look.style = style === "emoji" || (style === "photo" && photoOk) || (STYLES.includes(style) && has(BY_ID.get("cs:" + style)!)) ? style : "emoji";
    const chars: Record<string, { parts: Record<string, string>; colors: Record<string, string> }> = {};
    const savedChars = (saved.chars ?? {}) as Record<string, { parts?: Record<string, string>; colors?: Record<string, string> }>;
    for (const st of STYLES) {
      const d = DEFAULTS[st], s = savedChars[st] ?? {}, c = { parts: { ...d.parts }, colors: { ...d.colors } };
      for (const [opt, v] of Object.entries(s.parts ?? {})) {
        const it = BY_ID.get(`c:${st}:${opt}:${v}`);
        if (it && opt in d.parts && has(it)) c.parts[opt] = String(v);
      }
      for (const [opt, v] of Object.entries(s.colors ?? {})) {
        const it = BY_ID.get(`c:${st}:${opt}:${v}`);
        if (it && opt in d.colors && has(it)) c.colors[opt] = String(v);
      }
      chars[st] = c;
    }
    look.chars = chars;
    return look;
  }

  // ---------------- your own photo ----------------
  // Only for people the owner has switched it on for (the owner always).
  // A new photo is "pending" until the owner OKs it; until then only you see it.
  async function myPhoto() {
    const [{ data: al }, { data: ph }] = await Promise.all([
      isOwner ? Promise.resolve({ data: { user_id: uid } }) : db.from("photo_allowed").select("user_id").eq("user_id", uid).maybeSingle(),
      db.from("profile_photo").select("img,status").eq("user_id", uid).maybeSingle(),
    ]);
    const allowed = !!al;
    return { allowed, status: ph ? String(ph.status) : "", img: ph ? String(ph.img) : "", ok: allowed && !!ph && ph.status === "ok" };
  }

  async function state(full = true) {
    // Everyone starts with 5 Pounds and 150p (paid once, the first time).
    const { error: sbErr } = await db.rpc("start_bonus", { u: uid });
    if (sbErr) console.error("start_bonus", sbErr.message);
    const today = await syncDays();
    const achievements = await syncAchievements();
    const done = new Set(achievements.filter((a) => a.done).map((a) => a.id));
    const [{ data: lp }, { data: pl }, pounds, photo] = await Promise.all([
      db.from("levelup_progress").select("pts").eq("user_id", uid).maybeSingle(),
      db.from("profile_look").select("look,owned").eq("user_id", uid).maybeSingle(),
      balance(),
      myPhoto(),
    ]);
    const rules = { perPound: PER_POUND, subjectCap: SUBJECT_CAP, dayCap: DAY_CAP };
    if (!full) return { pounds, today, rules };
    // Bought items are kept; achievement and owner/helper items are worked
    // out fresh each time, so a helper who stops being one loses theirs.
    const owned: string[] = (Array.isArray(pl?.owned) ? pl!.owned.filter((x: unknown) => typeof x === "string") : [])
      .filter((id: string) => { const it = BY_ID.get(id); return !it || !it.only; });
    for (const it of ITEMS) if (it.ach && done.has(it.ach) && !owned.includes(it.id)) owned.push(it.id);
    for (const it of ITEMS) if (it.only && mayHave(it)) owned.push(it.id);
    if (isOwner && BY_ID.has("gh-photo") && !owned.includes("gh-photo")) owned.push("gh-photo");   // the founder always has the photo honour
    const ownedSet = new Set(owned);
    const has = (it: Item) => isFree(it) || ownedSet.has(it.id);
    const look = clean((pl?.look ?? {}) as Record<string, unknown>, has, photo.ok);
    if (look.style === "photo") look.photo = photo.img;
    const week = weekOf(), f = featured(week), dayNow = londonDay();
    const q = await queued(db);
    for (const r of q) if (r.kind === "week" && String(r.slot).slice(0, 10) === week && !f.ids.includes(r.item)) f.ids.push(r.item);
    const dayIds = daily(dayNow, new Set(f.ids));
    for (const id of dayIds) f.sale.add(id);
    for (const r of q) if (r.kind === "day" && String(r.slot).slice(0, 10) === dayNow && !dayIds.includes(r.item)) dayIds.push(r.item);
    const tomorrow = new Date(Date.parse(dayNow + "T12:00:00Z") + 86400000).toISOString().slice(0, 10);
    // The next Monday 00:00 in London (moves with the clocks): step forward until the week changes.
    let t = Date.now(); while (weekOf(new Date(t)) === week) t += 15 * 60_000;
    const next = new Date(t - (t % (15 * 60_000)));
    return { pts: Math.max(0, Number(lp?.pts ?? 0)), pounds, look, owned, achievements, today, rules,
      role: isOwner ? "owner" : isHelper ? "helper" : "",
      photo: { allowed: photo.allowed, status: photo.status, img: photo.allowed ? photo.img : "" },
      shop: { week, featured: f.ids, sale: [...f.sale], resets: next.toISOString(), daily: dayIds,
              dailyResets: londonMidnight(tomorrow),
              today: londonDay(), dayItems: ITEMS.filter((i) => dayOk(i)).map((i) => i.id) } };
  }
  /* Saves what you're wearing - never the list of things you own. That
     list only changes inside the database (shop_buy2, claim_item,
     give_item, trades), each in a locked transaction. Writing back a
     list read a moment earlier could undo a trade that finished in
     between, and lose (or copy) an item. */
  async function save(look: Record<string, unknown>, _owned?: string[]) {
    look = { ...look }; delete look.photo;   // the picture itself lives in profile_photo
    return await db.from("profile_look").upsert(
      { user_id: uid, look, updated: new Date().toISOString() }, { onConflict: "user_id" });
  }
  // Put one item on.
  function wear(look: Record<string, unknown>, it: Item) {
    if (SIMPLE.includes(it.part)) look[it.part] = it.id;
    else if (it.part === "style") look.style = it.v;
    else if (it.part === "char") {
      const chars = look.chars as Record<string, { parts: Record<string, string>; colors: Record<string, string> }>;
      const c = chars[it.style!];
      if (/Color$/.test(it.opt!)) c.colors[it.opt!] = it.v; else c.parts[it.opt!] = it.v;
      look.style = it.style;
    }
  }

  if (iAmSandboxed && ["tradeOffer", "tradeAccept", "marketSell", "marketBuy", "photo"].includes(String(body.action)))
    return json({ error: "Trading with pupils isn't available on test accounts." }, 403);
  if (iAmSandboxed && body.action === "players") return json({ people: [] });
  if (iAmSandboxed && body.action === "richList") return json({ error: "The rich list isn't shown on test accounts." }, 403);
  /* switches: shop */
  /* The Shop can be switched off by the admins (for everyone, or for one person). */
  if (["buy", "use", "outfit", "market", "marketBuy", "marketSell", "marketCancel", "tradeOffer", "tradeAccept", "tradeCancel", "tradeDecline",
       "stockTrade", "playBuy", "adventOpen", "saveMove", "saveMovePounds", "bankPay", "bankLoan"].includes(String(body.action))) {
    const { data: shopOk } = await db.rpc("feature_ok", { u: uid, f: "shop" });
    if (shopOk === false) return json({ error: "The Launchpad Shop is switched off for your account just now." }, 403);
  }
  // ---------------- the bank: bring it up to date on every visit ----------------
  const RANK: Record<string, number> = { mythic: 5, legendary: 4, epic: 3, rare: 2, common: 1 };
  let bankLocked = false;
  if (!["looks", "stats", "pounds", "players"].includes(String(body.action))) {
    const { data: tk, error: tkErr } = await db.rpc("bank_tick", { u: uid });
    if (tkErr) { if (!/bank_tick|does not exist|schema cache/i.test(tkErr.message)) console.error("bank_tick", tkErr.message); }
    else {
      const t = tk as { collect?: { id: number }[]; locked?: boolean };
      bankLocked = !!t?.locked;
      if (t?.collect?.length) {
        const { data: pl } = await db.from("profile_look").select("owned").eq("user_id", uid).maybeSingle();
        const owned = (Array.isArray(pl?.owned) ? pl!.owned : []) as string[];
        const pV = (it: Item) => Math.round(((it.cost ?? 0) + (it.pounds ?? 0) * 40) * (it.stock ? 1.5 : 1));
        const items = owned.map((i) => BY_ID.get(i)).filter((it): it is Item => !!it && !isFree(it) && !it.only && !it.gift)
          .sort((a, b) => (RANK[b.rarity] ?? 0) - (RANK[a.rarity] ?? 0) || pV(b) - pV(a))
          .map((it) => ({ id: it.id, value: pV(it), lim: !!it.stock }));
        for (const b of t.collect) {
          const { error } = await db.rpc("bank_collect", { u: uid, bid: b.id, items });
          if (error) console.error("bank_collect", error.message);
        }
        const { data: t2 } = await db.rpc("bank_locked", { u: uid });
        bankLocked = !!t2; countsCache.at = 0;
      }
    }
  }
  // While a bill is overdue (the 2 grace days) you can't spend, save or give anything away until it's paid.
  const spends = ["buy", "marketBuy", "tradeOffer", "tradeAccept", "playBuy"].includes(String(body.action)) ||
    (body.action === "stockTrade" && Number(body.shares) > 0) ||
    ((body.action === "saveMove" || body.action === "saveMovePounds") && Number(body.amount) > 0);
  if (bankLocked && spends && !(body.action === "buy" && isFree(BY_ID.get(String(body.item ?? "")) ?? ({ cost: 1 } as Item))))
    return json({ error: "You have an overdue bank bill. Pay it in Wallet → Bank before you spend anything.", bankLocked: true }, 403);

  if (body.action === "bank" || body.action === "bankNotice") {
    const { data, error } = await db.rpc("bank_status", { u: uid });
    if (error) return json({ error: "The bank isn't open yet." }, 500);
    const st = data as Record<string, unknown>;
    if (body.action === "bankNotice") return json({ reminders: st.reminders, locked: st.locked });
    const { data: lp } = await db.from("levelup_progress").select("pts").eq("user_id", uid).maybeSingle();
    return json({ ...st, pts: (lp as { pts?: number } | null)?.pts ?? 0 });
  }
  if (body.action === "bankPay") {
    const amt = body.amount == null || body.amount === "" ? null : Math.trunc(Number(body.amount));
    if (amt !== null && !(Number.isInteger(amt) && amt > 0)) return json({ error: "How much?" }, 400);
    const { data, error } = await db.rpc("bank_pay", { u: uid, bid: Number(body.id), amt });
    if (error) { console.error("bank_pay", error.message); return json({ error: "Couldn't pay just now." }, 500); }
    const r = data as { ok?: boolean; error?: string };
    if (!r?.ok) return json({ error: r?.error ?? "Couldn't pay that." }, 400);
    const { data: st } = await db.rpc("bank_status", { u: uid });
    const { data: lp } = await db.from("levelup_progress").select("pts").eq("user_id", uid).maybeSingle();
    return json({ ...(st as Record<string, unknown>), pts: (lp as { pts?: number } | null)?.pts ?? 0, ok: true });
  }
  if (body.action === "bankLoan") {
    if (iAmSandboxed) return json({ error: "Loans aren't available on test accounts." }, 403);
    const amt = Math.trunc(Number(body.amount)), weeks = Math.trunc(Number(body.weeks));
    if (!Number.isInteger(amt) || amt < 10 || amt > 1_000_000_000) return json({ error: "Borrow at least 10p." }, 400);
    const { data, error } = await db.rpc("bank_loan", { u: uid, amt, weeks });
    if (error) { console.error("bank_loan", error.message); return json({ error: "Couldn't do that just now." }, 500); }
    const r = data as { ok?: boolean; error?: string };
    if (!r?.ok) return json({ error: r?.error ?? "Couldn't lend that." }, 400);
    const { data: st } = await db.rpc("bank_status", { u: uid });
    const { data: lp } = await db.from("levelup_progress").select("pts").eq("user_id", uid).maybeSingle();
    return json({ ...(st as Record<string, unknown>), pts: (lp as { pts?: number } | null)?.pts ?? 0, ok: true });
  }

  if (body.action === "get") return json(await state());
  if (body.action === "pounds") {
    const before = Number(body.had);
    const st = await state(false) as { pounds: number };
    return json({ ...st, gained: Number.isFinite(before) && st.pounds > before ? st.pounds - before : 0 });
  }
  if (body.action === "stats") {
    if (Date.now() - countsCache.at > 120_000) {
      const { data, error } = await db.rpc("shop_counts");
      if (error) return json({ error: "Couldn't count owners." }, 500);
      countsCache = { at: Date.now(), data };
    }
    return json(countsCache.data);
  }

  // ---------------- other people's pictures, for the chat and the board ----------------
  // Only what's drawn: style + that style's parts, background, pattern,
  // face, frame, hat, sticker, name colour and tag. Owner/helper items
  // are only shown on someone who still is the owner / a helper.
  if (body.action === "looks") {
    const ids = (Array.isArray(body.ids) ? body.ids : []).map(String).filter((x) => /^[0-9a-f-]{36}$/i.test(x)).slice(0, 100);
    if (!ids.length) return json({ looks: {} });
    if (Date.now() - rolesCache.at > 60_000) {
      const emails = new Map<string, string>();
      for (let page = 1; page <= 20; page++) {
        const { data, error } = await db.auth.admin.listUsers({ page, perPage: 200 });
        if (error) break;
        for (const x of data.users) emails.set(x.id, (x.email ?? "").toLowerCase());
        if (data.users.length < 200) break;
      }
      const { data: hp } = await db.from("helpers").select("email");
      const hs = new Set(((hp ?? []) as { email: string }[]).map((h) => (h.email ?? "").toLowerCase()));
      const roles = new Map<string, string>();
      for (const [id, em] of emails) roles.set(id, em === OWNER ? "owner" : hs.has(em) ? "helper" : "");
      rolesCache = { at: Date.now(), roles };
    }
    const [{ data: rows }, { data: phs }, { data: als }] = await Promise.all([
      db.from("profile_look").select("user_id,look").in("user_id", ids),
      db.from("profile_photo").select("user_id,img").in("user_id", ids).eq("status", "ok"),
      db.from("photo_allowed").select("user_id").in("user_id", ids),
    ]);
    const allowedSet = new Set(((als ?? []) as { user_id: string }[]).map((x) => x.user_id));
    const photos = new Map(((phs ?? []) as { user_id: string; img: string }[]).map((x) => [x.user_id, x.img]));
    const looks: Record<string, unknown> = {};
    for (const r of (rows ?? []) as { user_id: string; look: Record<string, unknown> }[]) {
      const role = rolesCache.roles.get(r.user_id) ?? "";
      const ok = (it: Item) => !it.only || (it.only === "owner" ? role === "owner" : role === "helper" || role === "owner");
      const saved = r.look ?? {};
      const out: Record<string, unknown> = {};
      for (const part of SIMPLE) {
        if (part === "theme") continue;
        const it = BY_ID.get(String(saved[part] ?? ""));
        out[part] = it && it.part === part && ok(it) ? it.id : START[part];
      }
      const style = String(saved.style ?? "emoji");
      out.style = STYLES.includes(style) ? style : "emoji";
      if (style === "photo" && photos.has(r.user_id) && (role === "owner" || allowedSet.has(r.user_id))) {
        out.style = "photo"; out.photo = photos.get(r.user_id);
      }
      if (out.style !== "emoji") {
        const ch = ((saved.chars ?? {}) as Record<string, unknown>)[style];
        out.chars = { [style]: ch ?? DEFAULTS[style] };
      }
      looks[r.user_id] = out;
    }
    return json({ looks });
  }

  if (body.action === "use" || body.action === "buy") {
    const it = BY_ID.get(String(body.item ?? ""));
    if (!it) return json({ error: "There's no such thing in the shop." }, 400);
    const st = await state() as { owned: string[]; look: Record<string, unknown>; shop: { featured: string[]; sale: string[]; daily: string[] } };
    const has = isFree(it) || st.owned.includes(it.id);
    if (it.part === "char") {
      const styleItem = BY_ID.get("cs:" + it.style)!;
      if (!isFree(styleItem) && !st.owned.includes(styleItem.id)) return json({ error: `Unlock the ${styleItem.name} first.` }, 400);
    }
    if (!has) {
      if (body.action === "use") return json({ error: "Unlock it first." }, 400);
      if (it.only === "owner") return json({ error: "One of a kind - this belongs to the Launchpad's owner." }, 403);
      if (it.only === "helper") return json({ error: "Only helpers have this one." }, 403);
      if (it.ach) return json({ error: "This one only comes from an achievement." }, 400);
      if (it.gift) return json({ error: `${it.gift === "honour" ? "This is an honour" : "This is a thank-you for testers"} - only the Launchpad's founder can give it.` }, 400);
      if (it.days) {
        if (!dayOk(it)) return json({ error: `You can only get this on ${it.when ?? "its special day"}.` }, 400);
      }
      if (it.rotating && !st.shop.featured.includes(it.id) && !st.shop.daily.includes(it.id)) return json({ error: "That one isn't in the shop this week - watch the weekly shop!" }, 400);
      if (it.days) {
        const { error } = await db.rpc("claim_item", { u: uid, it: it.id });
        if (error) { console.error("claim_item", error.message); return json({ error: "Couldn't get that just now." }, 500); }
      } else {
        const p = price(it, new Set(st.shop.sale));
        /* One limited item a week each, so nobody can buy them all up. The
           row is the lock: a second one this week can't be written. */
        const wk = weekOf();
        if (it.stock) {
          const { error: lbErr } = await db.from("limited_buys").insert({ user_id: uid, week: wk, item: it.id });
          if (lbErr) return json({ error: "You've already bought a limited item this week - one each a week, so everyone gets a chance. Try the Market, or trade for it." }, 400);
        }
        const card = body.card === true && p.pence > 0;
        if (card && iAmSandboxed) return json({ error: "The card isn't available on test accounts." }, 403);
        const { data: r, error } = card
          ? await db.rpc("bank_card_buy", { u: uid, it: it.id, pence: p.pence, pounds: p.pounds, cap: it.stock ?? null })
          : await db.rpc("shop_buy2", { u: uid, it: it.id, pence: p.pence, pounds: p.pounds, cap: it.stock ?? null });
        const res = r as { ok?: boolean; error?: string };
        if (error || !res?.ok) {
          if (it.stock) await db.from("limited_buys").delete().eq("user_id", uid).eq("week", wk);
          if (error) { console.error("shop_buy", error.message); return json({ error: "Couldn't buy that just now." }, 500); }
          return json({ error: res?.error ?? "Couldn't buy that." }, 400);
        }
      }
      st.owned.push(it.id);
      countsCache.at = 0;
    }
    wear(st.look, it);
    const { error: e2 } = await save(st.look, st.owned);
    if (e2) { console.error("profile_look", e2.message); return json({ error: "Couldn't save that." }, 500); }
    return json(await state());
  }

  if (body.action === "outfit") {
    const st = await state() as { owned: string[]; look: Record<string, unknown> };
    const ownedSet = new Set(st.owned);
    const want = (body.look ?? {}) as Record<string, unknown>;
    const look = clean(want, (it) => isFree(it) || ownedSet.has(it.id), (await myPhoto()).ok);
    const { error } = await save(look, st.owned);
    if (error) { console.error("profile_look", error.message); return json({ error: "Couldn't save that." }, 500); }
    return json(await state());
  }

  // ---------------- trading ----------------
  // People are shown by first name and initial only - never an email.
  async function people() {
    if (Date.now() - peopleCache.at > 120_000) {
      const list: { id: string; name: string }[] = [];
      const userOf = new Map<string, string>();
      // The names typed in on the admin page (school accounts have none of their own).
      const { data: profs } = await db.from("profiles").select("id,name");
      const set = new Map(((profs ?? []) as { id: string; name?: string }[]).map((p) => [p.id, String(p.name ?? "").trim()]));
      for (let page = 1; page <= 20; page++) {
        const { data, error } = await db.auth.admin.listUsers({ page, perPage: 200 });
        if (error) break;
        for (const x of data.users) {
          const md = (((x.identities ?? [])[0]?.identity_data ?? {}) as Record<string, string>);  // set by Microsoft/Google, not the pupil
          const full = String(set.get(x.id) || md.full_name || md.name || "").trim().split(/\s+/).filter(Boolean);
          const user = username(String(x.email ?? "")); userOf.set(x.id, user);
          if (String(x.email ?? "").toLowerCase() === OWNER) ownerId = x.id;
          const name = full.length ? full[0] + (full.length > 1 ? " " + full[full.length - 1][0].toUpperCase() + "." : "") : user || "Player " + x.id.slice(0, 4);
          if (!sandboxIds.has(x.id)) list.push({ id: x.id, name });
        }
        if (data.users.length < 200) break;
      }
      // Two people with the same name: add their username so you know who's who.
      const seen = new Map<string, number>(); for (const p of list) seen.set(p.name, (seen.get(p.name) ?? 0) + 1);
      for (const p of list) if ((seen.get(p.name) ?? 0) > 1) p.name += " (" + (userOf.get(p.id) ?? p.id.slice(0, 4)) + ")";
      peopleCache = { at: Date.now(), list };
    }
    return peopleCache.list;
  }
  async function ownedOf(id: string) {
    const { data } = await db.from("profile_look").select("owned").eq("user_id", id).maybeSingle();
    return (Array.isArray(data?.owned) ? data!.owned : []).filter((x: unknown) => typeof x === "string") as string[];
  }
  const side = (x: unknown) => {
    const o = (x ?? {}) as Record<string, unknown>;
    const items = [...new Set((Array.isArray(o.items) ? o.items : []).map(String))];
    const n = (v: unknown) => Math.floor(Number(v ?? 0));
    return { items, pence: n(o.pence), pounds: n(o.pounds) };
  };

  if (body.action === "players") {
    return json({ people: (await people()).filter((p) => p.id !== uid).sort((a, b) => a.name.localeCompare(b.name)) });
  }
  if (body.action === "inventory") {
    const id = String(body.id ?? "");
    if (!/^[0-9a-f-]{36}$/i.test(id)) return json({ error: "Who?" }, 400);
    return json({ items: (await ownedOf(id)).filter((i) => tradeable(BY_ID.get(i))) });
  }
  /* ---- trade safety ----
     A rough value for each side, in pence (a Launchpad Pound counts as
     40p, and a limited item half as much again), so a lopsided trade can
     be spotted. The person who'd lose out has to say they're sure, and
     anyone giving away something with 5 or fewer copies in the world is
     always asked. */
  const POUND_P = 40;
  const itemValue = (it?: Item) => !it ? 0 : it.gift === "honour" ? 2000 : Math.round(((it.cost ?? 0) + (it.pounds ?? 0) * POUND_P) * (it.stock ? 1.5 : 1));
  const sideValue = (sd: { items?: string[]; pence?: number; pounds?: number }) =>
    (sd.items ?? []).reduce((n, i) => n + itemValue(BY_ID.get(i)), 0) + (sd.pence ?? 0) + (sd.pounds ?? 0) * POUND_P;
  function risk(give: { items?: string[]; pence?: number; pounds?: number }, get: { items?: string[]; pence?: number; pounds?: number }) {
    const gv = sideValue(give), wv = sideValue(get), why: string[] = [];
    if (gv > wv * 2 + POUND_P) why.push(`You're giving about ${gv}p worth and getting about ${wv}p worth.`);
    for (const i of give.items ?? []) { const it = BY_ID.get(i); if (it?.stock && it.stock <= 5) why.push(`${it.name} is one of only ${it.stock} in the world - you might never get it back.`); }
    return { gv, wv, why };
  }

  if (body.action === "trades") {
    const [{ data: inc }, { data: out }] = await Promise.all([
      db.from("trades").select("*").eq("to_id", uid).order("created", { ascending: false }).limit(30),
      db.from("trades").select("*").eq("from_id", uid).order("created", { ascending: false }).limit(30),
    ]);
    const names = new Map((await people()).map((p) => [p.id, p.name]));
    const fmt = (t: Record<string, unknown>, mine: boolean) => {
      // the values from this person's point of view: what they give, what they get
      const give = (mine ? t.give : t.want) as { items?: string[] }, get = (mine ? t.want : t.give) as { items?: string[] };
      const rk = risk(give, get);
      return { id: t.id, mine, status: t.status, created: t.created, closed: t.closed,
        expires: new Date(new Date(String(t.created)).getTime() + 3 * 864e5).toISOString(),
        who: names.get(String(mine ? t.to_id : t.from_id)) ?? "Someone", give: t.give, want: t.want,
        youGive: rk.gv, youGet: rk.wv, check: rk.why };
    };
    return json({ trades: [...(inc ?? []).map((t) => fmt(t, false)), ...(out ?? []).map((t) => fmt(t, true))]
      .sort((a, b) => String(b.created).localeCompare(String(a.created))) });
  }
  if (body.action === "tradeView") {
    const { data: r, error } = await db.rpc("trade_view", { tid: Number(body.id), me: uid });
    if (error) return json({ error: "Couldn't open that offer." }, 500);
    const res = r as { ok?: boolean; error?: string; wait?: number };
    if (!res?.ok) return json({ error: res?.error ?? "That offer is closed." }, 400);
    return json({ ok: true, wait: res.wait ?? 5 });
  }

  if (body.action === "tradeOffer") {
    const to = String(body.to ?? "");
    if (!/^[0-9a-f-]{36}$/i.test(to) || to === uid) return json({ error: "Pick someone to trade with." }, 400);
    if (!(await people()).some((p) => p.id === to)) return json({ error: "No such person." }, 404);
    const give = side(body.give), want = side(body.want);
    for (const v of [give.pence, give.pounds, want.pence, want.pounds]) if (!Number.isInteger(v) || v < 0 || v > 2_000_000_000) return json({ error: "Amounts must be whole numbers." }, 400);
    if (!give.items.length && !want.items.length) return json({ error: "A trade needs at least one item in it." }, 400);
    if (give.items.length > 6 || want.items.length > 6) return json({ error: "Up to 6 items on each side." }, 400);
    for (const i of [...give.items, ...want.items]) if (!tradeable(BY_ID.get(i))) return json({ error: `${BY_ID.get(i)?.name ?? "That"} can't be traded.` }, 400);
    const [mine, theirs] = await Promise.all([ownedOf(uid), ownedOf(to)]);
    if (give.items.some((i) => !mine.includes(i))) return json({ error: "You can only offer things you own." }, 400);
    if (want.items.some((i) => !theirs.includes(i))) return json({ error: "They don't own one of the things you asked for." }, 400);
    if (give.items.some((i) => theirs.includes(i)) || want.items.some((i) => mine.includes(i))) return json({ error: "Someone already has one of those." }, 400);
    const { count } = await db.from("trades").select("id", { count: "exact", head: true }).eq("from_id", uid).eq("status", "open");
    if ((count ?? 0) >= 10) return json({ error: "You have 10 offers waiting already - cancel one first." }, 400);
    const { count: toThem } = await db.from("trades").select("id", { count: "exact", head: true }).eq("from_id", uid).eq("to_id", to).eq("status", "open");
    if ((toThem ?? 0) >= 3) return json({ error: "You already have 3 offers waiting for them - let them answer first." }, 400);
    const rk = risk(give, want);
    if (rk.why.length && body.sure !== true) return json({ error: "Are you sure?", check: rk.why, gv: rk.gv, wv: rk.wv }, 409);
    const { error } = await db.from("trades").insert({ from_id: uid, to_id: to, give, want, gv: rk.gv, wv: rk.wv });
    if (error) { console.error("trades", error.message); return json({ error: "Couldn't send the offer." }, 500); }
    return json({ ok: true });
  }
  if (body.action === "tradeAccept") {
    const { data: t } = await db.from("trades").select("give,want,to_id,status").eq("id", Number(body.id)).maybeSingle();
    if (!t || t.to_id !== uid || t.status !== "open") return json({ error: "That offer is closed." }, 400);
    const rk = risk(t.want as { items?: string[] }, t.give as { items?: string[] });   // you give what they want
    if (rk.why.length && body.sure !== true) return json({ error: "Are you sure?", check: rk.why, gv: rk.gv, wv: rk.wv }, 409);
    const { data: r, error } = await db.rpc("trade_accept", { tid: Number(body.id), me: uid });
    if (error) { console.error("trade_accept", error.message); return json({ error: "Couldn't do the trade." }, 500); }
    const res = r as { ok?: boolean; error?: string };
    if (!res?.ok) return json({ error: res?.error ?? "Couldn't do the trade." }, 400);
    countsCache.at = 0;
    return json(await state());
  }
  if (body.action === "tradeDecline" || body.action === "tradeCancel") {
    const col = body.action === "tradeDecline" ? "to_id" : "from_id";
    const { data, error } = await db.from("trades").update({ status: body.action === "tradeDecline" ? "declined" : "cancelled", closed: new Date().toISOString() })
      .eq("id", Number(body.id)).eq(col, uid).eq("status", "open").select("id");
    if (error || !data?.length) return json({ error: "That offer is already closed." }, 400);
    return json({ ok: true });
  }

  /* ---------------- the market ----------------
     Put something you own up for sale at a price you choose (pence,
     Pounds or both). Whoever buys it first gets it; the item stays yours
     until then. Same safety as trading: lopsided prices for very rare
     things ask "are you sure?", and buyers get a review countdown in the page. */
  if (body.action === "market") {
    const { data, error } = await db.from("market").select("*").eq("status", "open").order("created", { ascending: false }).limit(200);
    if (error) return json({ error: "The market isn't open yet." }, 500);
    const names = new Map((await people()).map((p) => [p.id, p.name]));
    const rows = ((data ?? []) as Record<string, any>[]).filter((l) => BY_ID.get(l.item));
    const { data: mine } = await db.from("market").select("*").eq("seller", uid).neq("status", "open").order("created", { ascending: false }).limit(10);
    return json({ listings: rows.map((l) => ({ id: l.id, item: l.item, pence: l.pence, pounds: l.pounds, created: l.created,
      mine: l.seller === uid, seller: l.seller === uid ? "You" : iAmSandboxed ? "A player" : names.get(l.seller) ?? "Someone",
      value: itemValue(BY_ID.get(l.item)) })),
      history: ((mine ?? []) as Record<string, any>[]).map((l) => ({ id: l.id, item: l.item, pence: l.pence, pounds: l.pounds, status: l.status, closed: l.closed })) });
  }
  if (body.action === "marketSell") {
    const it = BY_ID.get(String(body.item ?? ""));
    if (!it || !tradeable(it)) return json({ error: "That can't be sold." }, 400);
    const pence = Math.floor(Number(body.pence ?? 0)), pounds = Math.floor(Number(body.pounds ?? 0));
    /* Any price at all - even free. (Just whole numbers that fit.) */
    if (![pence, pounds].every((v) => Number.isInteger(v) && v >= 0 && v <= 2_000_000_000)) return json({ error: "Prices must be whole numbers." }, 400);
    if (!(await ownedOf(uid)).includes(it.id)) return json({ error: "You can only sell things you own." }, 400);
    const { count } = await db.from("market").select("id", { count: "exact", head: true }).eq("seller", uid).eq("status", "open");
    if ((count ?? 0) >= 5) return json({ error: "You have 5 things for sale already - take one down first." }, 400);
    const rk = risk({ items: [it.id] }, { pence, pounds });
    if (rk.why.length && body.sure !== true) return json({ error: "Are you sure?", check: rk.why }, 409);
    const { error } = await db.from("market").insert({ seller: uid, item: it.id, pence, pounds });
    if (error) return json({ error: /market_one|duplicate/.test(error.message) ? "That's already for sale." : "Couldn't put it up for sale." }, 400);
    return json({ ok: true });
  }
  if (body.action === "marketCancel") {
    const { data, error } = await db.from("market").update({ status: "cancelled", closed: new Date().toISOString() })
      .eq("id", Number(body.id)).eq("seller", uid).eq("status", "open").select("id");
    if (error || !data?.length) return json({ error: "That's not for sale any more." }, 400);
    return json({ ok: true });
  }
  if (body.action === "marketBuy") {
    const { data: r, error } = await db.rpc("market_buy", { lid: Number(body.id), me: uid });
    if (error) { console.error("market_buy", error.message); return json({ error: "Couldn't buy it just now." }, 500); }
    const res = r as { ok?: boolean; error?: string };
    if (!res?.ok) return json({ error: res?.error ?? "Couldn't buy it." }, 400);
    countsCache.at = 0;
    return json(await state());
  }

  /* The Stock Market: made-up companies (stocks.ts). Prices are worked
     out here; stock_trade() (stocks.sql) moves the pence and shares. */
  async function stocksView() {
    // Monday's dividends, if any are due (stock_roll keeps track of the weeks).
    const { data: roll, error: rerr } = await db.rpc("stock_roll", { u: uid, dps: dividends() });
    if (rerr) console.error("stock_roll", rerr.message);
    const [{ data: hold }, { data: tr }, { data: lp }, { data: dv }] = await Promise.all([
      db.from("stock_holdings").select("sym,shares,spent").eq("user_id", uid).gt("shares", 0),
      db.from("stock_trades").select("sym,shares,price,at,cur").eq("user_id", uid).order("at", { ascending: false }).limit(20),
      db.from("levelup_progress").select("pts").eq("user_id", uid).maybeSingle(),
      db.from("stock_divs").select("sym,amount,at").eq("user_id", uid).order("at", { ascending: false }).limit(10),
    ]);
    const [{ data: holdP }, { data: pb }] = await Promise.all([
      db.from("stock_holdings_pounds").select("sym,shares,spent").eq("user_id", uid).gt("shares", 0),
      db.rpc("pounds_bal", { u: uid })]);
    return { ...market(), holdings: hold ?? [], holdingsPounds: holdP ?? [], pounds: Number(pb ?? 0), poundP: 40,
      trades: tr ?? [], divs: dv ?? [], divPaid: (roll as { paid?: number } | null)?.paid ?? 0,
      pts: (lp as { pts?: number } | null)?.pts ?? 0 };
  }
  if (body.action === "stocks") return json(await stocksView());
  if (body.action === "stockTrade") {
    const sym = String(body.sym ?? ""), n = Math.trunc(Number(body.shares));
    const c = BY_SYM.get(sym);
    if (!c) return json({ error: "There's no company called that." }, 400);
    if (!Number.isInteger(n) || n === 0 || Math.abs(n) > 100_000_000) return json({ error: "How many shares? (1 to 100,000,000)" }, 400);
    const inPounds = body.cur === "pounds";
    // Shares bought with Pounds: a Launchpad Pound counts as 40p (as in trading), rounded up, at least 1.
    const price = inPounds ? Math.max(1, Math.ceil(priceOf(sym) / 40)) : priceOf(sym);
    const { data, error } = await db.rpc(inPounds ? "stock_trade_pounds" : "stock_trade", { u: uid, s: sym, n, price });
    if (error) { console.error("stock_trade", error.message); return json({ error: "Couldn't do that just now." }, 500); }
    const r = data as { ok?: boolean; error?: string; need?: number; have?: number; held?: number };
    if (!r?.ok) return json({ error: r?.error === "need" ? (inPounds ? `That costs ${r.need} Pounds and you have ${r.have}.` : `That costs ${r.need}p and you have ${r.have}p.`)
      : r?.error === "few" ? `You only have ${r.held} ${c.name} share${r.held === 1 ? "" : "s"}.` : (r?.error ?? "Couldn't do that.") }, 400);
    return json({ ok: true, price, ...(await stocksView()) });
  }

  // ---------------- savings account ----------------
  // 1% a week on the least that was saved all week, at most 100p a week
  // (money2.sql). Weeks run Monday to Sunday, London time.
  async function savingsView() {
    const { error } = await db.rpc("savings_accrue", { u: uid });
    if (error) console.error("savings_accrue", error.message);
    const [{ data: sv }, { data: lg }, { data: lp }] = await Promise.all([
      db.from("savings").select("bal,low,wk,bal_pounds,low_pounds").eq("user_id", uid).maybeSingle(),
      db.from("savings_log").select("kind,amount,at").eq("user_id", uid).order("at", { ascending: false }).limit(20),
      db.from("levelup_progress").select("pts").eq("user_id", uid).maybeSingle(),
    ]);
    const s = (sv ?? { bal: 0, low: 0 }) as { bal: number; low: number; bal_pounds?: number; low_pounds?: number };
    const { data: pb } = await db.rpc("pounds_bal", { u: uid });
    return { bal: s.bal, low: s.low, next: Math.min(100, Math.floor(s.low * 0.01)), rate: 1, cap: 100,
      balPounds: s.bal_pounds ?? 0, nextPounds: Math.min(3, Math.floor((s.low_pounds ?? 0) * 0.01)), capPounds: 3,
      pounds: Number(pb ?? 0), log: lg ?? [], pts: (lp as { pts?: number } | null)?.pts ?? 0 };
  }
  if (body.action === "savings") return json(await savingsView());
  if (body.action === "saveMovePounds") {
    const amt = Math.trunc(Number(body.amount));
    if (!Number.isInteger(amt) || amt === 0 || Math.abs(amt) > 1_000_000_000_000_000) return json({ error: "How many Pounds?" }, 400);
    const { data, error } = await db.rpc("savings_move_pounds", { u: uid, amt });
    if (error) { console.error("savings_move_pounds", error.message); return json({ error: "Couldn't do that just now." }, 500); }
    const r = data as { ok?: boolean; error?: string };
    if (!r?.ok) return json({ error: r?.error ?? "Couldn't do that." }, 400);
    return json({ ok: true, ...(await savingsView()) });
  }
  if (body.action === "saveMove") {
    const amt = Math.trunc(Number(body.amount));
    if (!Number.isInteger(amt) || amt === 0 || Math.abs(amt) > 1_000_000_000_000_000) return json({ error: "How much?" }, 400);
    const { data, error } = await db.rpc("savings_move", { u: uid, amt });
    if (error) { console.error("savings_move", error.message); return json({ error: "Couldn't do that just now." }, 500); }
    const r = data as { ok?: boolean; error?: string };
    if (!r?.ok) return json({ error: r?.error ?? "Couldn't do that." }, 400);
    return json({ ok: true, ...(await savingsView()) });
  }

  // ---------------- the rich list ----------------
  // Pence + savings + shares at today's prices. Names only (first name and
  // initial), never amounts other than the total. Everyone is on it, the owner too.
  if (body.action === "richList") {
    const ppl = await people();
    if (Date.now() - richCache.at > 60_000) {
      const { data, error } = await db.rpc("rich_list");
      if (error) { console.error("rich_list", error.message); return json({ error: "Couldn't make the list." }, 500); }
      const rows = ((data ?? []) as { user_id: string; pts: number; saved: number; shares: Record<string, number> }[]).map((r) => {
        const sh = Object.entries(r.shares ?? {}).reduce((n, [sym, k]) => n + priceOf(sym) * Number(k), 0);
        return { id: r.user_id, pence: Number(r.pts) || 0, saved: Number(r.saved) || 0, shares: sh, worth: (Number(r.pts) || 0) + (Number(r.saved) || 0) + sh };
      }).sort((a, b) => b.worth - a.worth);   // the owner is on it too (since 3 Dec 2026)
      richCache = { at: Date.now(), rows };
    }
    const name = new Map(ppl.map((p) => [p.id, p.name]));
    // Only real, named accounts: test (sandbox) accounts and deleted accounts are left out, not shown as "A player".
    // (A test account still sees itself.)
    const rows = richCache.rows.filter((r) => name.has(r.id) || r.id === uid);
    const top = rows.slice(0, 10).map((r, i) => ({ rank: i + 1, name: name.get(r.id) ?? "You", worth: r.worth, me: r.id === uid }));
    const at = rows.findIndex((r) => r.id === uid);
    return json({ top, me: at < 0 ? null : { rank: at + 1, of: rows.length, ...rows[at], id: undefined } });
  }

  // ---------------- the advent calendar ----------------
  // A door a day from 1 to 24 December (London time). Behind each one: a
  // few pence (the same for everyone on that day), and 50p on the 24th.
  const adventPence = (y: number, d: number) => {
    if (d === 24) return 50;
    let h = 2166136261; for (const c of `advent|${y}|${d}`) h = Math.imul(h ^ c.charCodeAt(0), 16777619);
    return 3 + ((h >>> 0) % 10);
  };
  function adventToday() {
    const [y, m, d] = londonDay().split("-").map(Number);
    return { y, open: m === 12 && d <= 24, day: m === 12 ? Math.min(d, 25) : 0 };
  }
  if (body.action === "advent") {
    const t = adventToday();
    const { data } = await db.from("advent").select("day,amount").eq("user_id", uid).eq("yr", t.y);
    return json({ year: t.y, open: t.open, today: t.day, opened: data ?? [] });
  }
  if (body.action === "adventOpen") {
    const t = adventToday();
    if (!t.open) return json({ error: "The advent calendar opens on 1 December." }, 400);
    const { data, error } = await db.rpc("advent_open", { u: uid, y: t.y, d: t.day, amt: adventPence(t.y, t.day) });
    if (error) { console.error("advent_open", error.message); return json({ error: "Couldn't open it just now." }, 500); }
    const r = data as { ok?: boolean; error?: string; amount?: number };
    if (!r?.ok) return json({ error: r?.error ?? "Couldn't open it." }, 400);
    return json({ ok: true, day: t.day, amount: r.amount });
  }

  /* Time on the 3D game: the first half hour each day is free, then 5p
     for each half hour after that (play_time.sql). */
  if (body.action === "playTime") {
    const sec = Math.max(0, Math.min(35, Math.floor(Number(body.sec) || 0)));
    const { data, error } = await db.rpc("play_tick", { u: uid, d: londonDay(), sec });
    if (error) { console.error("play_tick", error.message); return json({ error: "Couldn't check your play time." }, 500); }
    return json(data);
  }
  if (body.action === "playBuy") {
    const { data, error } = await db.rpc("play_buy", { u: uid, d: londonDay() });
    if (error) { console.error("play_buy", error.message); return json({ error: "Couldn't buy more time." }, 500); }
    const r = data as { ok?: boolean; error?: string };
    if (!r?.ok) return json({ error: r?.error ?? "Couldn't buy more time." }, 400);
    return json(r);
  }

  // A fun game (arcade, doodles) finished: a few pence, capped per day in play_pence().
  if (body.action === "played") {
    const game = String(body.game ?? "game").replace(/[^a-z0-9_-]/gi, "").slice(0, 30) || "game";
    const score = Math.max(0, Math.min(1_000_000, Math.floor(Number(body.score) || 0)));
    const { data, error } = await db.rpc("play_pence", { u: uid, game, score });
    if (error) { console.error("play_pence", error.message); return json({ gained: 0 }); }
    return json(data);
  }

  // ---------------- wallet: a bank statement ----------------
  if (body.action === "statement") {
    const [{ data: lb }, { data: pc }] = await Promise.all([
      db.from("pounds_ledger").select("key,amount,at").eq("user_id", uid).order("at", { ascending: false }).limit(80),
      db.from("pence_log").select("key,amount,at").eq("user_id", uid).order("at", { ascending: false }).limit(120),
    ]);
    return json({ pounds: lb ?? [], pence: pc ?? [] });
  }

  // Upload (or replace) your photo: a small JPEG the page has already
  // resized and re-drawn (which also drops any location data in it).
  if (body.action === "photo") {
    const ph = await myPhoto();
    if (!ph.allowed) return json({ error: "Photos are a reward - the Launchpad's owner turns them on for people." }, 403);
    const img = String(body.img ?? "");
    if (!/^data:image\/jpeg;base64,[A-Za-z0-9+/=]+$/.test(img) || img.length > 200000) return json({ error: "That picture didn't work - try a different one." }, 400);
    const status = isOwner ? "ok" : "pending";
    const { error } = await db.from("profile_photo").upsert({ user_id: uid, img, status, at: new Date().toISOString() }, { onConflict: "user_id" });
    if (error) { console.error("profile_photo", error.message); return json({ error: "Couldn't save the photo." }, 500); }
    return json(await state());
  }
  if (body.action === "photoRemove") {
    await db.from("profile_photo").delete().eq("user_id", uid);
    const st = await state() as { owned: string[]; look: Record<string, unknown> };
    return json(st);
  }

  return json({ error: "Don't know how to do that." }, 400);
});
