# Changelog

## 0.3 (4 Dec 2026) - auto-ban
- `absorb_offence(ip, kind, weight)` for your server code; `absorb_hit(key, max, secs, ip)` reports an address when a limit trips
- The watcher turns offence points into timed bans (`ban_points` in `ban_window_minutes`; `ban_minutes`, doubling for repeat offenders up to `ban_max_minutes`). Only offences after an address's last ban count
- Shared networks are never banned: an address that many accounts sign in from (Supabase sessions or the sign-in audit log, `shared_ip_users`) is logged as `shared_ip` instead. Plus a never-ban list (private ranges built in; add your school/office with `absorb never-ban`)
- `absorb-banner` (host side, every 15 s): firewalld runtime rich rules with timeouts (never a full reload), else nftables sets with timeouts; also Docker's DOCKER-USER chain. Never bans an address that's on SSH right now, or the server itself
- Commands: `bans`, `ban`, `unban`, `offences`, `never-ban`, `never-bans`; settings `autoban`, `ban_points`, `ban_window_minutes`, `ban_minutes`, `ban_max_minutes`, `shared_ip_users`
- 71 database tests (15 new) + banner tests against a mocked firewall

## 0.2 (3 Dec 2026)
- Ledger guards (rows of + / - amounts) and `only_if` filters (guard only gifts, say)
- `absorb.allow()`: one-time pre-approval for big changes your server code has double-checked
- Mint alarm per column (all accounts together), optional freeze of the top receiver
- Supabase admin sign-ins: `absorb.sessions()`, `absorb.signout()`, automatic end after `admin_session_hours`
- Doctor: guards with no limits, admins signed in too long or on too many devices
- Fix: accounts already over the cap can still spend
- Fix: unfreezing someone no longer gets undone by the next watcher run
- New command line (`cli/absorb`) with options for every guard setting

## 0.1 (2 Dec 2026)
- Doctor, balance guards, watcher, rate limit
