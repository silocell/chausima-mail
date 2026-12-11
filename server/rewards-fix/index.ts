// =====================================================================
// givepoints - "Rewards" on the main admin panel.
//
// The main owner account (the Google one), and the school account while its admin switch is on.
// Not helpers, not the demo.
//   {action:"list"}                      -> {people:[{id,email,pts,pounds,photo,photoStatus,given}], photos:[pending]}
//   {action:"give", id, amount}          -> pence (Level Up points), no limit
//   {action:"givePounds", id, amount}    -> Launchpad Pounds, no limit
//   {action:"giveItem", id, item}        -> any shop item (a limited one uses a copy)
//   {action:"photoAllow", id, on}        -> let someone upload their own photo (or stop)
//   {action:"photoReview", id, ok}       -> approve / turn down a waiting photo
//   {action:"giveItemAll", item, only?, except?} -> one item to everyone, or to the usernames in "only" (26paaa or full email)
//   {action:"trades"}                    -> the latest 40 trades
//   {action:"tradeUndo", id}             -> put a finished trade back
//   {action:"limited"}                   -> limited items: copies out, limit, who has them
//   {action:"itemReturn", id, item}      -> take any item back from someone (limited ones go back into the shop)
//   {action:"take"|"takePounds", id, amount} -> take pence / Pounds back (never below 0)
//   {action:"owned", id}                 -> what someone owns
//   {action:"setCap", item, cap}         -> how many copies may exist (1-5, or null = catalogue)
//   {action:"queueList"|"queueAdd"|"queueRemove"} -> the shop schedule (items for a day or a week)
// Every gift is recorded (points_grants, pounds_grants, item_gifts).
//
// Since 3 Dec 2026 (after the school account was used to give out trillions while left signed in):
//  - (Until 11 Dec 2026 the school account could only look here. Since then it can change things again while its
//    admin switch is on, at Shiv's request.)
//  - A gift over BIG (pence or Pounds) also needs the secret admin password (public.admin_secret, the same one as
//    the school-admin switch; 5 wrong tries in 15 minutes locks it).
//  - Every change is written to public.reward_log: who, what, to whom, how much, when, and from which address.
// =====================================================================
import { createClient } from "jsr:@supabase/supabase-js@2";
import CATALOG from "./catalog.ts";

const OWNER = "shivkforindia@gmail.com";   // keep equal to ADMIN_EMAILS in admin
const MAX = 1_000_000_000_000;   // a trillion
const BIG = 1_000_000;           // gifts above this need the secret admin password
// What the school account may still do here: look, and approve photos.
const LOOK_ONLY = new Set(["list", "trades", "limited", "owned", "queueList", "photoReview"]);
const PHOTO_ITEM = "gh-photo";   // the "Own photo" honour
// Usernames are the part of the email before the @, except where set here.
const USERNAMES: Record<string, string> = { [OWNER]: "shivk" };
const username = (email: string) => USERNAMES[email.toLowerCase()] ?? email.split("@")[0];                     // per gift, just to catch typos
type Item = { id: string; name: string; part: string; only?: string; stock?: number; gift?: string };
const BY_ID = new Map<string, Item>((CATALOG.items as Item[]).map((i) => [i.id, i]));

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, "content-type": "application/json" } });
const isId = (x: unknown) => /^[0-9a-f-]{36}$/i.test(String(x ?? ""));

const b64 = (s: string) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
// The secret admin password: stored as  pbkdf2_sha256$<iterations>$<salt b64>$<hash b64>  (same as schooladmin)
async function secretMatches(secret: string, stored: string): Promise<boolean> {
  const [kind, it, salt, hash] = stored.split("$");
  if (kind !== "pbkdf2_sha256" || !it || !salt || !hash) return false;
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), "PBKDF2", false, ["deriveBits"]);
  const want = b64(hash);
  const got = new Uint8Array(await crypto.subtle.deriveBits(
    { name: "PBKDF2", hash: "SHA-256", salt: b64(salt), iterations: Number(it) }, key, want.length * 8));
  if (got.length !== want.length) return false;
  let diff = 0;
  for (let i = 0; i < got.length; i++) diff |= got[i] ^ want[i];
  return diff === 0;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "POST only." }, 405);
  const auth = req.headers.get("Authorization") ?? "";
  if (!auth.startsWith("Bearer ")) return json({ error: "Not signed in." }, 401);

  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
  const { data: u } = await db.auth.getUser(auth.slice(7));
  if (!u?.user) return json({ error: "Not signed in." }, 401);
  const meEmail = (u.user.email ?? "").toLowerCase();
  const isOwner = meEmail === OWNER;
  let xaEnabled = false;
  if (!isOwner) {
    // The school account (26kush) is a full Rewards admin while the switch on the owner panel is on.
    const { data: xa } = await db.from("extra_admins").select("enabled").eq("email", meEmail).maybeSingle();
    if (!xa?.enabled) return json({ error: "Only the main admin account can give rewards." }, 403);
    xaEnabled = true;
  }

  let body: Record<string, unknown> = {};
  try { body = await req.json(); } catch { /* empty */ }
  const action = String(body.action ?? "");
  // 11 Dec 2026: Shiv asked for the school account to make changes again while its admin switch is on.
  // The safeguards from 3 Dec stay for everyone: gifts over BIG need the secret admin password, and every change
  // is written to reward_log. Turning the switch off (owner panel) makes it a helper again at once.
  if (!isOwner && !xaEnabled && !LOOK_ONLY.has(action))
    return json({ error: "Rewards can only be changed by an admin account." }, 403);

  // Who did what, from where - kept for every change (reads aren't logged).
  const ip = (req.headers.get("x-forwarded-for") ?? "").split(",")[0].trim() || req.headers.get("x-real-ip") || "";
  const ua = (req.headers.get("user-agent") ?? "").slice(0, 200);
  async function log(what: Record<string, unknown>) {
    const { error } = await db.from("reward_log").insert({ by_email: meEmail, action, ip, ua, ...what });
    if (error) console.error("reward_log", error.message);
  }

  // Big gifts need the secret admin password too.
  async function secretOk(): Promise<Response | null> {
    const { data: sec } = await db.from("admin_secret").select("hash").eq("id", 1).maybeSingle();
    if (!sec?.hash) return json({ error: "Gifts over " + BIG.toLocaleString() + " need the secret admin password, and none is set yet - set one on the server first." }, 503);
    const since = new Date(Date.now() - 15 * 60_000).toISOString();
    const { count } = await db.from("admin_secret_fails").select("at", { count: "exact", head: true }).gte("at", since);
    if ((count ?? 0) >= 5) return json({ error: "Too many wrong tries of the secret admin password. Wait 15 minutes." }, 429);
    const secret = String(body.secret ?? "");
    if (!secret) return json({ error: "Gifts over " + BIG.toLocaleString() + " need your secret admin password.", needSecret: true }, 428);
    if (secret.length > 200 || !(await secretMatches(secret, sec.hash))) {
      await db.from("admin_secret_fails").insert({});
      await log({ target: String(body.id ?? ""), amount: Number(body.amount) || null, note: "wrong secret" });
      return json({ error: "Wrong secret admin password.", needSecret: true }, 403);
    }
    await db.from("admin_secret_fails").delete().gte("at", "1970-01-01");
    return null;
  }

  async function who(id: string) {
    const { data } = await db.auth.admin.getUserById(id);
    return data?.user ?? null;
  }

  if (body.action === "list") {
    const users: { id: string; email?: string }[] = [];
    for (let page = 1; page <= 20; page++) {
      const { data, error } = await db.auth.admin.listUsers({ page, perPage: 200 });
      if (error) return json({ error: "Couldn't read the accounts." }, 500);
      users.push(...data.users);
      if (data.users.length < 200) break;
    }
    const [{ data: lp }, { data: led }, { data: al }, { data: ph }] = await Promise.all([
      db.from("levelup_progress").select("user_id,pts"),
      db.from("pounds_ledger").select("user_id,amount"),
      db.from("photo_allowed").select("user_id"),
      db.from("profile_photo").select("user_id,status,img,at"),
    ]);
    const pts = new Map(((lp ?? []) as { user_id: string; pts: number }[]).map((r) => [r.user_id, r.pts]));
    const lpBal = new Map<string, number>();
    for (const r of (led ?? []) as { user_id: string; amount: number }[]) lpBal.set(r.user_id, (lpBal.get(r.user_id) ?? 0) + r.amount);
    const allowed = new Set(((al ?? []) as { user_id: string }[]).map((r) => r.user_id));
    const photos = (ph ?? []) as { user_id: string; status: string; img: string; at: string }[];
    const pStatus = new Map(photos.map((r) => [r.user_id, r.status]));
    const email = new Map(users.map((x) => [x.id, x.email ?? ""]));
    const people = users.map((x) => ({ id: x.id, email: x.email ?? "", user: username(x.email ?? ""), pts: pts.get(x.id) ?? 0, pounds: lpBal.get(x.id) ?? 0,
      owner: (x.email ?? "").toLowerCase() === OWNER, photo: allowed.has(x.id), photoStatus: pStatus.get(x.id) ?? "" }))
      .sort((a, b) => a.email.localeCompare(b.email));
    const waiting = photos.filter((r) => r.status === "pending").map((r) => ({ id: r.user_id, email: email.get(r.user_id) ?? "", img: r.img, at: r.at }));
    return json({ people, photos: waiting });
  }

  if (body.action === "give" || body.action === "givePounds") {
    const id = String(body.id ?? "");
    if (!isId(id)) return json({ error: "Which account?" }, 400);
    const amount = Number(body.amount);
    if (!Number.isInteger(amount) || amount < 1 || amount > MAX) return json({ error: `Give a whole number from 1 to ${MAX.toLocaleString()}.` }, 400);
    if (!(await who(id))) return json({ error: "No such account." }, 404);
    if (amount > BIG) {
      const no = await secretOk(); if (no) return no;
      // HWL Absorb guards gifts over BIG: pre-approve just this one (ignored if Absorb isn't installed).
      const { error: ae } = await db.rpc("absorb_allow", { p_who: id, p_amount: amount, p_seconds: 120, p_reason: "givepoints: " + meEmail + " typed the secret" });
      if (ae && !/absorb_allow|does not exist|schema cache/i.test(ae.message)) console.error("absorb_allow", ae.message);
    }
    const pounds = body.action === "givePounds";
    const { data, error } = await db.rpc(pounds ? "grant_pounds" : "grant_points", { u: id, amt: amount });
    if (error) { console.error("grant", error.message); return json({ error: "Couldn't give that." }, 500); }
    const r = data as { ok?: boolean; error?: string; pts?: number; pounds?: number };
    if (!r?.ok) return json({ error: r?.error ?? "Couldn't give that." }, 400);
    await log({ target: id, amount });
    return json({ ok: true, pts: r.pts, pounds: r.pounds });
  }

  /* Take money back. Never below nothing: if they have less, it takes what they have. */
  if (body.action === "take" || body.action === "takePounds") {
    const id = String(body.id ?? "");
    if (!isId(id)) return json({ error: "Which account?" }, 400);
    const amount = Number(body.amount);
    if (!Number.isInteger(amount) || amount < 1 || amount > 1_000_000_000_000_000) return json({ error: "Take a whole number, 1 or more." }, 400);
    const pounds = body.action === "takePounds";
    const { data, error } = await db.rpc(pounds ? "take_pounds" : "take_points", { u: id, amt: amount });
    if (error) { console.error("take", error.message); return json({ error: "Couldn't take that." }, 500); }
    const r = data as { ok?: boolean; error?: string; taken?: number; pts?: number; pounds?: number };
    if (!r?.ok) return json({ error: r?.error ?? "Couldn't take that." }, 400);
    await log({ target: id, amount: -(r.taken ?? amount) });
    return json({ ok: true, taken: r.taken, pts: r.pts, pounds: r.pounds });
  }

  if (body.action === "giveItem") {
    const id = String(body.id ?? "");
    if (!isId(id)) return json({ error: "Which account?" }, 400);
    const it = BY_ID.get(String(body.item ?? ""));
    if (!it) return json({ error: "There's no such item." }, 400);
    if (it.only) return json({ error: "Founder and Helper items can't be given - they come with being the founder or a helper." }, 400);
    if (!(await who(id))) return json({ error: "No such account." }, 404);
    const { data, error } = await db.rpc("give_item", { u: id, it: it.id, cap: it.stock ?? null });
    if (error) { console.error("give_item", error.message); return json({ error: "Couldn't give that." }, 500); }
    const r = data as { ok?: boolean; error?: string };
    if (!r?.ok) return json({ error: r?.error ?? "Couldn't give that." }, 400);
    // The "Own photo" honour switches photo uploads on for them.
    if (it.id === PHOTO_ITEM) await db.from("photo_allowed").upsert({ user_id: id }, { onConflict: "user_id" });
    await log({ target: id, item: it.id });
    return json({ ok: true, item: it.name });
  }

  /* One item to every account at once (a tag for all the testers, say),
     leaving out any emails listed. Limited items aren't allowed here -
     it would use up copies by the handful. */
  if (body.action === "giveItemAll") {
    const it = BY_ID.get(String(body.item ?? ""));
    if (!it) return json({ error: "There's no such item." }, 400);
    if (it.only) return json({ error: "Founder and Helper items can't be given - they come with being the founder or a helper." }, 400);

    /* People can be named by username (26paaa - the part before the @)
       or by full email. "only" limits the gift to those people; "except"
       leaves people out. */
    const names = (x: unknown) => new Set((Array.isArray(x) ? x : []).map((e) => String(e).trim().toLowerCase().replace(/^@/, "")).filter(Boolean));
    const skip = names(body.except), only = names(body.only);
    const matches = (set: Set<string>, email: string) => set.has(email) || set.has(username(email));
    const users: { id: string; email?: string }[] = [];
    for (let page = 1; page <= 20; page++) {
      const { data, error } = await db.auth.admin.listUsers({ page, perPage: 200 });
      if (error) return json({ error: "Couldn't read the accounts." }, 500);
      users.push(...data.users);
      if (data.users.length < 200) break;
    }
    if (it.gift === "honour" && !only.size) return json({ error: `${it.name} is an honour - type the usernames of the people who should get it.` }, 400);
    if (it.stock && !only.size) return json({ error: `${it.name} is limited to ${it.stock} - type the usernames of the people who should get it.` }, 400);
    if (only.size) {
      const unknown = [...only].filter((n) => !users.some((x) => matches(new Set([n]), (x.email ?? "").toLowerCase())));
      if (unknown.length) return json({ error: `No account called ${unknown.join(", ")} - check the spelling.` }, 400);
    }
    let gave = 0, had = 0, left = 0, failed = 0;
    for (const x of users) {
      const em = (x.email ?? "").toLowerCase();
      if (only.size && !matches(only, em)) continue;
      if (matches(skip, em)) { left++; continue; }
      const { data, error } = await db.rpc("give_item", { u: x.id, it: it.id, cap: it.stock ?? null });
      if (error) { console.error("give_item all", error.message); failed++; continue; }
      if (it.id === PHOTO_ITEM) await db.from("photo_allowed").upsert({ user_id: x.id }, { onConflict: "user_id" });
      if ((data as { ok?: boolean })?.ok) gave++; else had++;
    }
    await log({ item: it.id, note: `gave ${gave}${only.size ? " (only " + [...only].join(" ") + ")" : " (everyone)"}` });
    return json({ ok: true, item: it.name, gave, had, left, failed });
  }

  /* Trades: the latest 40 with who, what and rough values, and an undo
     for finished ones (everything goes back, if both still have it). */
  if (body.action === "trades") {
    const { data, error } = await db.from("trades").select("*").order("created", { ascending: false }).limit(40);
    if (error) return json({ error: "Couldn't read the trades." }, 500);
    const ids = [...new Set((data ?? []).flatMap((t: { from_id: string; to_id: string }) => [t.from_id, t.to_id]))];
    const email = new Map<string, string>();
    await Promise.all(ids.map(async (id) => { const x = await who(id); email.set(id, x?.email ?? id.slice(0, 8)); }));
    const name = (i: string) => BY_ID.get(i)?.name ?? i;
    const side = (x: { items?: string[]; pence?: number; pounds?: number }) =>
      [...(x?.items ?? []).map(name), ...(x?.pence ? [x.pence + "p"] : []), ...(x?.pounds ? ["🪙 " + x.pounds] : [])].join(", ") || "nothing";
    return json({ trades: (data ?? []).map((t: Record<string, any>) => ({
      id: t.id, status: t.status, created: t.created, closed: t.closed, note: t.note,
      from: email.get(t.from_id), to: email.get(t.to_id), give: side(t.give), want: side(t.want), gv: t.gv, wv: t.wv })) });
  }
  if (body.action === "tradeUndo") {
    const { data, error } = await db.rpc("trade_undo", { tid: Number(body.id) });
    if (error) { console.error("trade_undo", error.message); return json({ error: "Couldn't undo it." }, 500); }
    const r = data as { ok?: boolean; error?: string };
    if (!r?.ok) return json({ error: r?.error ?? "Couldn't undo it." }, 400);
    await log({ note: "trade " + Number(body.id) });
    return json({ ok: true });
  }

  /* Limited items: how many exist, the most there can be, who has them.
     "Take back" removes a copy from someone and puts it back in the shop
     (it comes round again in the weekly shop); the limit can be set from
     1 to 5 (never below how many exist). */
  if (body.action === "limited") {
    const lim = (CATALOG.items as Item[]).filter((i) => i.stock);
    const [{ data: st }, { data: looks }] = await Promise.all([
      db.from("shop_stock").select("item,sold,cap"),
      db.from("profile_look").select("user_id,owned"),
    ]);
    const stock = new Map(((st ?? []) as { item: string; sold: number; cap: number | null }[]).map((r) => [r.item, r]));
    const holders = new Map<string, string[]>();
    for (const r of (looks ?? []) as { user_id: string; owned: string[] }[]) for (const i of r.owned ?? []) {
      if (!holders.has(i)) holders.set(i, []); holders.get(i)!.push(r.user_id);
    }
    const ids = [...new Set(lim.flatMap((i) => holders.get(i.id) ?? []))];
    const email = new Map<string, string>();
    await Promise.all(ids.map(async (id) => { const x = await who(id); email.set(id, x?.email ?? id.slice(0, 8)); }));
    return json({ items: lim.map((i) => { const r = stock.get(i.id);
      return { id: i.id, name: i.name, part: i.part, rarity: (i as Item & { rarity?: string }).rarity, base: i.stock, cap: r?.cap ?? null, sold: r?.sold ?? 0,
        owners: (holders.get(i.id) ?? []).map((u) => ({ id: u, email: email.get(u), user: username(email.get(u) ?? "") })) }; }) });
  }
  /* What someone owns - for "Take an item away". */
  if (body.action === "owned") {
    const id = String(body.id ?? "");
    if (!isId(id)) return json({ error: "Who?" }, 400);
    const { data, error } = await db.from("profile_look").select("owned").eq("user_id", id).maybeSingle();
    if (error) return json({ error: "Couldn't read what they have." }, 500);
    const items = (Array.isArray(data?.owned) ? data!.owned : []).filter((x: unknown) => typeof x === "string" && BY_ID.has(x as string));
    return json({ items });
  }
  if (body.action === "itemReturn") {
    const id = String(body.id ?? ""), it = BY_ID.get(String(body.item ?? ""));
    if (!isId(id) || !it) return json({ error: "Which item, from whom?" }, 400);
    const { data, error } = await db.rpc("item_return", { u: id, it: it.id, lim: !!it.stock });
    if (error) { console.error("item_return", error.message); return json({ error: "Couldn't take it back." }, 500); }
    const r = data as { ok?: boolean; error?: string };
    if (!r?.ok) return json({ error: r?.error ?? "Couldn't take it back." }, 400);
    if (it.id === PHOTO_ITEM) await db.from("photo_allowed").delete().eq("user_id", id);
    await log({ target: id, item: it.id });
    return json({ ok: true, item: it.name });
  }
  if (body.action === "setCap") {
    const it = BY_ID.get(String(body.item ?? ""));
    if (!it || !it.stock) return json({ error: "That isn't a limited item." }, 400);
    const n = body.cap === null || body.cap === "" ? null : Math.floor(Number(body.cap));
    const { data, error } = await db.rpc("set_cap", { it: it.id, n });
    if (error) { console.error("set_cap", error.message); return json({ error: "Couldn't change it." }, 500); }
    const r = data as { ok?: boolean; error?: string };
    if (!r?.ok) return json({ error: r?.error ?? "Couldn't change it." }, 400);
    return json({ ok: true });
  }

  /* The shop schedule: queue an item for a day (today's deals) or a week
     (the weekly shop). A week is given by its Monday. */
  if (body.action === "queueList") {
    const from = new Date(Date.now() - 86400000).toISOString().slice(0, 10);
    const { data, error } = await db.from("shop_queue").select("*").gte("slot", from).order("slot").limit(300);
    if (error) return json({ error: "The schedule isn't set up yet." }, 500);
    return json({ queue: ((data ?? []) as Record<string, any>[]).map((r) => ({ id: r.id, kind: r.kind, slot: String(r.slot).slice(0, 10), item: r.item, name: BY_ID.get(r.item)?.name ?? r.item })) });
  }
  if (body.action === "queueAdd") {
    const kind = String(body.kind ?? ""), slot = String(body.slot ?? ""), it = BY_ID.get(String(body.item ?? ""));
    if (!["day", "week"].includes(kind) || !/^\d{4}-\d{2}-\d{2}$/.test(slot)) return json({ error: "Pick a day or a week." }, 400);
    if (!it || it.only) return json({ error: "Pick an item that can be sold." }, 400);
    if (kind === "week" && new Date(slot + "T12:00:00Z").getUTCDay() !== 1) return json({ error: "A week starts on a Monday." }, 400);
    if (slot < new Date(Date.now() - 86400000).toISOString().slice(0, 10)) return json({ error: "That's in the past." }, 400);
    const { error } = await db.from("shop_queue").insert({ kind, slot, item: it.id });
    if (error) return json({ error: /duplicate|unique/.test(error.message) ? "It's already queued then." : "Couldn't queue it." }, 400);
    return json({ ok: true, item: it.name });
  }
  if (body.action === "queueRemove") {
    const { error } = await db.from("shop_queue").delete().eq("id", Number(body.id));
    if (error) return json({ error: "Couldn't remove it." }, 500);
    return json({ ok: true });
  }

  if (body.action === "photoAllow") {
    const id = String(body.id ?? "");
    if (!isId(id) || !(await who(id))) return json({ error: "Which account?" }, 400);
    // Kept in step with the "Own photo" honour item: switching it on gives the item, off takes it back.
    if (body.on) {
      const { error } = await db.from("photo_allowed").upsert({ user_id: id }, { onConflict: "user_id" });
      if (error) return json({ error: "Couldn't change that." }, 500);
      await db.rpc("give_item", { u: id, it: PHOTO_ITEM, cap: null });
    } else {
      await db.from("photo_allowed").delete().eq("user_id", id);
      await db.rpc("item_return", { u: id, it: PHOTO_ITEM, lim: false });
    }
    return json({ ok: true });
  }

  if (body.action === "photoReview") {
    const id = String(body.id ?? "");
    if (!isId(id)) return json({ error: "Whose photo?" }, 400);
    const { data, error } = await db.from("profile_photo").update({ status: body.ok ? "ok" : "no" }).eq("user_id", id).select("user_id");
    if (error || !data?.length) return json({ error: "That photo isn't there any more." }, 400);
    return json({ ok: true });
  }

  return json({ error: "Don't know how to do that." }, 400);
});
