#!/usr/bin/env bash
# Whole-site lockdown gate. Safe to re-run. Never reloads the firewall. Secrets are made here, never printed.
#   sudo bash install.sh
# After it: choose your lockdown passphrase (hidden prompt):  sudo hwl-lock-pin
# Then HWL Admin's lockdown switch closes every site; type LOGIN on the lock screen + your passphrase to get in for 1 hour.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"; CF=/etc/caddy/Caddyfile
say() { echo "== $*"; }
say "service user and files"
id hwllock >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin hwllock
mkdir -p /usr/local/lib/hwl-lock /etc/hwl-lock /etc/hwl-lock-secret
install -m 644 "$HERE/hwl_lock.py" /usr/local/lib/hwl-lock/hwl_lock.py
install -m 644 "$HERE/lock-screen.js" /usr/local/lib/hwl-lock/lock-screen.js
install -m 755 "$HERE/hwl-lock-pin" /usr/local/bin/hwl-lock-pin
install -m 755 "$HERE/hwl-lock-flag" /usr/local/bin/hwl-lock-flag
[ -s /etc/hwl-lock-secret/key ] || python3 -c 'import secrets; print(secrets.token_hex(32))' > /etc/hwl-lock-secret/key
chown root:hwllock /etc/hwl-lock-secret /etc/hwl-lock-secret/key; chmod 750 /etc/hwl-lock-secret; chmod 640 /etc/hwl-lock-secret/key
[ ! -f /etc/hwl-lock-secret/pass ] || { chown root:hwllock /etc/hwl-lock-secret/pass; chmod 640 /etc/hwl-lock-secret/pass; }
chmod 755 /etc/hwl-lock
if command -v selinuxenabled >/dev/null && selinuxenabled; then chcon -R -t httpd_sys_content_t /etc/hwl-lock 2>/dev/null || true; fi
say "the service"
cat > /etc/systemd/system/hwl-lock.service <<'U'
[Unit]
Description=HWL lockdown gate (auth.chausima.com/hwl-lock)
After=network-online.target
[Service]
User=hwllock
ExecStart=/usr/bin/python3 /usr/local/lib/hwl-lock/hwl_lock.py
Restart=always
RestartSec=2
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
MemoryMax=200M
[Install]
WantedBy=multi-user.target
U
systemctl daemon-reload; systemctl enable -q hwl-lock; systemctl restart hwl-lock; sleep 1
curl -fsS http://127.0.0.1:8743/hwl-lock/health >/dev/null && echo "hwl-lock: running" || { echo "hwl-lock: NOT running"; journalctl -u hwl-lock -n 20 --no-pager; exit 1; }
say "Caddy: every website block asks the gate first"
[ -f $CF ] || { echo "no Caddyfile"; exit 1; }
cp $CF $CF.before-lockdown
python3 - "$CF" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
s = re.sub(r"\n\(hwl_lockdown\) \{.*?\n\}\n", "\n", s, flags=re.S)                 # old snippet
s = re.sub(r"\t# hwl-lock-route.*?# hwl-lock-route-end\n", "", s, flags=re.S)      # old auth route
lines = s.split("\n"); out = []
for i, l in enumerate(lines):
    out.append(l)
    if l and not l[0].isspace() and not l.startswith(("#", "(", "}")) and l.rstrip().endswith("{") and l.strip() != "{":
        nxt = lines[i + 1] if i + 1 < len(lines) else ""
        if "import hwl_lockdown" not in nxt:
            out.append("\timport hwl_lockdown")
s = "\n".join(out)
if "# hwl-signin-route" in s:
    add = ("\t# hwl-lock-route\n\t@hwllockapi {\n\t\thost auth.chausima.com\n\t\tpath /hwl-lock/*\n\t}\n"
           "\thandle @hwllockapi {\n\t\trequest_body {\n\t\t\tmax_size 2KB\n\t\t}\n\t\treverse_proxy 127.0.0.1:8743\n\t}\n\t# hwl-lock-route-end\n")
    i = s.index("\t# hwl-signin-route"); s = s[:i] + add + s[i:]
s = s.rstrip("\n") + """

(hwl_lockdown) {
	@hwllock {
		file {
			root /etc/hwl-lock
			try_files /on
		}
		not path /hwl-lock/*
	}
	forward_auth @hwllock 127.0.0.1:8743 {
		uri /hwl-lock/check
	}
}
"""
open(p, "w").write(s)
print("sites covered:", len(re.findall(r"import hwl_lockdown", s)))
PY
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1; then systemctl reload caddy && echo "Caddy reloaded"
else cp $CF.before-lockdown $CF; echo "Caddy didn't accept it - put back"; caddy validate --config $CF --adapter caddyfile 2>&1 | tail -5; exit 1; fi
say "HWL Admin (its lockdown switch now closes the gate too)"
if [ -f /usr/local/lib/hwl-admin/agent.py ] && [ -f "$HERE/../hwl-admin/agent.py" ]; then
  install -m 700 "$HERE/../hwl-admin/agent.py" /usr/local/lib/hwl-admin/agent.py; systemctl restart hwl-admin && echo "HWL Admin agent updated"
else echo "HWL Admin agent isn't installed here - run server/hwl-admin/install.sh"; fi
say "check (gate is OFF now, so everything should answer normally)"
echo "state: $(curl -s https://auth.chausima.com/hwl-lock/state.json || echo 'no answer')   (want {\"locked\": false ...})"
echo "site:  $(curl -s -o /dev/null -w '%{http_code}' https://auth.chausima.com/ || echo 'no answer')   (want 200 or a redirect)"
[ -s /etc/hwl-lock-secret/pass ] && echo "passphrase: set" || { echo "passphrase: NOT SET YET. Run:  sudo hwl-lock-pin   (you type it, hidden)"; }
echo "Test it any time: sudo hwl-lock-flag on  (all sites close)  /  sudo hwl-lock-flag off"
