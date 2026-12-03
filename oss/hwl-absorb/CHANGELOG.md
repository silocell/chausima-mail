# Changelog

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
