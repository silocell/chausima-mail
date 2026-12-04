# Roadmap

Absorb grows in layers. Each one works on its own; together they cover a site from the database out.

| Layer | Status | What |
|---|---|---|
| Database | **0.2 - done** | doctor, balance + ledger guards, filters, pre-approval, mint alarm, admin sign-ins, rate limit |
| Auto-ban | **0.3 - done** | addresses that keep failing get timed firewall bans (firewalld runtime rules / nftables timeouts + Docker's DOCKER-USER; never a full reload), doubling for repeat offenders; shared networks (schools, offices) are never banned; never bans whoever is on SSH. CrowdSec bouncer: later |
| Shield writer | next | an AI reads Absorb's log and proposes **declarative** shields (never raw code): a guard, a rate limit, a ban. Each is tested on a copy, expires by itself, and only goes live when a human approves it |
| Web | planned | Coraza WAF + OWASP Core Rule Set as a Caddy module, managed from the same command line |
| Server | optional | Tetragon or Falco rules for the database and web server processes |
| Kernel | optional | a connector for Shirudo-style kernel shields on hosts that support them (patched kernel, TPM 2.0, UKI boot) |
| Dashboard | planned | one page: doctor report, log, frozen accounts, pending shields to approve |
