# Roadmap

Absorb grows in layers. Each one works on its own; together they cover a site from the database out.

| Layer | Status | What |
|---|---|---|
| Database | **0.2 - done** | doctor, balance + ledger guards, filters, pre-approval, mint alarm, admin sign-ins, rate limit |
| Auto-ban | next | IPs that keep hitting limits get timed bans (firewalld / nftables timeouts - never a full firewall reload), with a CrowdSec bouncer option |
| Shield writer | planned | an AI reads Absorb's log and proposes **declarative** shields (never raw code): a guard, a rate limit, a ban. Each is tested on a copy, expires by itself, and only goes live when a human approves it |
| Web | planned | Coraza WAF + OWASP Core Rule Set as a Caddy module, managed from the same command line |
| Server | optional | Tetragon or Falco rules for the database and web server processes |
| Kernel | optional | a connector for Shirudo-style kernel shields on hosts that support them (patched kernel, TPM 2.0, UKI boot) |
| Dashboard | planned | one page: doctor report, log, frozen accounts, pending shields to approve |
