# HWL Absorb

A safety net for websites built on **Postgres or Supabase**. When something tries to make money,
points or power appear out of nowhere, Absorb **absorbs** it: the number stays as it was, the rest
of the change still saves, and the attempt is written to a log nobody can edit.

It was built after real attacks on a school website: browser-console cheating, a guessed password,
and an admin account left signed in on a school computer that was used to hand out trillions.

## What it does

| Part | What it's for |
|---|---|
| `absorb.doctor()` | Finds holes: tables with row security off, "anyone can write" policies, money or admin columns the browser can change, powerful functions that never check who's calling, admins signed in for days |
| `absorb.guard(...)` | A safety net on a number column: caps, biggest single rise, most per hour, frozen accounts. Works on **balances** and on **ledgers** (rows of + and - amounts), and can watch **only some changes** (e.g. only gifts) |
| `absorb.allow(...)` | Your server code double-checked something big (asked for a password, a second admin)? Pre-approve it once. Everything else above the limits is still absorbed |
| `absorb.watch()` | Every minute: freezes accounts that keep hitting the guard, sounds a **mint alarm** when far more is created in an hour than normal, ends **admin sign-ins** older than N hours (Supabase) |
| `absorb_hit(...)` | A rate limit for your edge functions |
| `absorb_offence(ip, kind)` + `absorb-banner` | **Auto-ban (0.3)**: report bad attempts; addresses that pass `ban_points` get timed firewall bans that lift by themselves. A school or office network (many accounts behind one address) is never banned |
| `absorb` | A command line for all of the above |

## Quick start

```sh
git clone https://github.com/silocell/hwl-absorb && cd hwl-absorb
export DATABASE_URL=postgres://postgres:...@host:5432/postgres      # or ABSORB_PSQL="docker exec -i supabase-db psql -U supabase_admin -d postgres"
install/install.sh                    # installs the "absorb" schema, the command and (on Linux) a 1-minute watcher
absorb doctor                         # what's wrong, worst first, with the fix for each
absorb guard public.profiles coins --step 500 --hour 5000 --max 1000000
absorb guard public.ledger amount --owner user_id --ledger --step 1000000 --only-if "key like 'gift:%'"
absorb set admin_session_hours 8      # Supabase: admin sign-ins end after 8 hours
absorb log
absorb bans                           # auto-ban: who's blocked now (absorb ban / unban / never-ban)
```

On hosted Supabase (no server of your own) run `select absorb.watch()` every minute with pg_cron;
the installer does that for you when pg_cron is there.

**Never add `absorb` to your API's exposed schemas.** Supabase only exposes `public`, `storage` and
`graphql_public` unless you change it; the installer refuses to run if `absorb` is exposed.

## How a guard decides

1. Not one of the changes it watches (`only_if` says no)? Let it through.
2. An admin (signed-in email or id in `absorb.admins`)? Let it through and record it.
3. Otherwise absorb it if it: came straight from the browser, goes below the minimum, rises above the cap
   (someone already over the cap can still *spend*), rises more than `max_step` at once, makes more than
   `max_per_hour` in an hour (that also freezes them), or the account is frozen and it's a rise.
4. Absorbed - unless server code pre-approved exactly this rise with `absorb.allow()` (never for
   browser writes).

## Tests

`tests/run.sh` starts a throwaway Postgres set up like Supabase and runs 49 checks, including a replay
of the real attack (ten trillion-point gifts in a minute). Needs Postgres 14+ or Docker.

## Roadmap

See [docs/ROADMAP.md](docs/ROADMAP.md): web firewall rules, automatic IP bans, an AI that writes
temporary, tested "shields" a human approves, and a connector for kernel-level tools such as Shirudo.

## Licence

MIT. Made by HWL Systems.
