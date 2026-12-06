#!/usr/bin/env bash
# Google and Microsoft sign-in show auth.chausima.com instead of hehs-live.duckdns.org.
#   Their sign-in screens name the address they send people back to (the "callback"). This moves that callback
#   from https://hehs-live.duckdns.org/auth/v1/callback to https://auth.chausima.com/auth/v1/callback.
#   The server already answers on auth.chausima.com (server/auth), so only the sign-in service's setting changes.
#
#   FIRST add the new callback in both consoles, keeping the old one too:
#     Google Cloud > APIs & Services > Credentials > your OAuth client > Authorised redirect URIs
#     Microsoft Entra > App registrations > your app > Authentication > Redirect URIs (Web)
#   Then:  sudo bash install.sh      (it asks before changing anything, and puts it back if the check fails)
#   Undo:  sudo bash install.sh --undo
# Never prints secrets: only setting names. Never touches the firewall.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
SB=/home/opc/supabase; NEW=https://auth.chausima.com/auth/v1/callback
ENVF=$SB/.env; COMP=$SB/docker-compose.yml
[ -f "$ENVF" ] && [ -f "$COMP" ] || { echo "Supabase isn't at $SB - nothing changed"; exit 1; }
BK=/root/auth-domain-backup

restart_auth() {
  local svc; svc=$(docker inspect supabase-auth --format '{{index .Config.Labels "com.docker.compose.service"}}' 2>/dev/null || echo auth)
  ( cd $SB && docker compose up -d --force-recreate --no-deps "$svc" >/dev/null 2>&1 ) || docker restart supabase-auth >/dev/null
  for _ in $(seq 1 30); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' https://auth.chausima.com/auth/v1/health -H "apikey: $(sed -n 's/^ANON_KEY=//p' $ENVF | tr -d '"')")" = 200 ] && return 0
    sleep 2
  done
  return 1
}

if [ "${1:-}" = "--undo" ]; then
  [ -d $BK ] || { echo "no backup to put back"; exit 1; }
  cp $BK/.env $ENVF; cp $BK/docker-compose.yml $COMP
  restart_auth && echo "Put back: Google and Microsoft use the old address again." || echo "Put back, but the sign-in service isn't answering yet: check 'docker ps'."
  exit 0
fi

echo "== where the callback is set (names only)"
python3 - "$ENVF" "$COMP" <<'PY' > /tmp/auth-domain.plan
import re, sys
env, comp = open(sys.argv[1]).read(), open(sys.argv[2]).read()
plan = []
for prov in ("GOOGLE", "AZURE"):
    m = re.search(rf"(?m)^\s*GOTRUE_EXTERNAL_{prov}_REDIRECT_URI:\s*(\S.*)$", comp)
    if m:
        v = m.group(1).strip().strip('"\'')
        ref = re.fullmatch(r"\$\{(\w+)\}", v)
        if ref:
            plan.append(("env", ref.group(1), prov))
        elif "API_EXTERNAL_URL" in v:
            plan.append(("compose", f"GOTRUE_EXTERNAL_{prov}_REDIRECT_URI", prov))
        else:
            plan.append(("compose", f"GOTRUE_EXTERNAL_{prov}_REDIRECT_URI", prov))
    else:
        m = re.search(rf"(?m)^({prov}\w*REDIRECT\w*)=", env)
        if m:
            plan.append(("env", m.group(1), prov))
        elif re.search(rf"GOTRUE_EXTERNAL_{prov}_ENABLED", comp):
            plan.append(("compose-add", f"GOTRUE_EXTERNAL_{prov}_REDIRECT_URI", prov))
for kind, name, prov in plan:
    print(kind, name, prov)
PY
if [ ! -s /tmp/auth-domain.plan ]; then
  echo "Google and Microsoft sign-in settings weren't found in $COMP - nothing changed."
  echo "Setting names that mention them:"; grep -oE '\b[A-Z_]*(GOOGLE|AZURE)[A-Z_]*\b' $ENVF $COMP | sort -u | sed 's/^/  /'
  exit 1
fi
while read -r kind name prov; do echo "  $prov: $name (in $([ "$kind" = env ] && echo .env || echo docker-compose.yml))"; done < /tmp/auth-domain.plan

echo
echo "Have you added  $NEW  as a redirect URI in BOTH Google Cloud and Microsoft Entra"
read -r -p "(keeping the old one too)? Type yes to switch: " ok
[ "$ok" = yes ] || { echo "Nothing changed."; exit 0; }

mkdir -p $BK && cp $ENVF $BK/.env && cp $COMP $BK/docker-compose.yml
python3 - "$ENVF" "$COMP" "$NEW" /tmp/auth-domain.plan <<'PY'
import re, sys
envf, compf, new, planf = sys.argv[1:5]
env, comp = open(envf).read(), open(compf).read()
for line in open(planf):
    kind, name, prov = line.split()
    if kind == "env":
        env = re.sub(rf"(?m)^{name}=.*$", f"{name}={new}", env) if re.search(rf"(?m)^{name}=", env) else env.rstrip("\n") + f"\n{name}={new}\n"
    elif kind == "compose":
        comp = re.sub(rf"(?m)^(\s*{name}:\s*).*$", lambda m: m.group(1) + new, comp)
    else:   # compose-add: beside the provider's ENABLED line, same indent
        comp = re.sub(rf"(?m)^(\s*)(GOTRUE_EXTERNAL_{prov}_ENABLED:.*)$", lambda m: f"{m.group(1)}{m.group(2)}\n{m.group(1)}{name}: {new}", comp, count=1)
open(envf, "w").write(env); open(compf, "w").write(comp)
PY

echo "== restart the sign-in service"
if ! restart_auth; then
  cp $BK/.env $ENVF; cp $BK/docker-compose.yml $COMP; restart_auth || true
  echo "The sign-in service didn't come back - the old setting is back."; exit 1
fi

echo "== check"
KEY=$(sed -n 's/^ANON_KEY=//p' $ENVF | tr -d '"')
for prov in google azure; do
  loc=$(curl -s -o /dev/null -w '%{redirect_url}' "https://auth.chausima.com/auth/v1/authorize?provider=$prov&redirect_to=https://auth.chausima.com/" -H "apikey: $KEY")
  case "$loc" in
    *auth.chausima.com%2Fauth%2Fv1%2Fcallback*|*auth.chausima.com/auth/v1/callback*) echo "  $prov: sends people back to auth.chausima.com";;
    "") echo "  $prov: not switched on";;
    *) echo "  $prov: still the old address";;
  esac
done
echo "Done. Try signing in with Google and with Microsoft at https://auth.chausima.com/"
echo "If either says 'redirect URI mismatch', run:  sudo bash install.sh --undo"
