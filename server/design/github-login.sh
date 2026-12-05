#!/usr/bin/env bash
# Sign Chausima Design's update checks in to GitHub, so the server gets 5,000 checks an hour instead of 60.
#   sudo bash github-login.sh          paste a read-only token when asked (it isn't shown, or printed anywhere)
#   sudo bash github-login.sh logout   forget it
# The token is kept in /etc/chausima-design/github-token, readable by root only, and only ever sent to
# api.github.com. Make it read-only, for public repositories only, with an expiry date.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
F=/etc/chausima-design/github-token
if [ "${1:-}" = logout ]; then rm -f "$F"; echo "Signed out: update checks are back to 60 an hour."; exit 0; fi

mkdir -p /etc/chausima-design && chmod 700 /etc/chausima-design
echo "Paste your GitHub token and press Enter (nothing will show as you paste):"
IFS= read -rs T; echo
T="$(printf '%s' "$T" | tr -d '[:space:]')"
if ! printf '%s' "$T" | grep -Eq '^[A-Za-z0-9_]{20,255}$'; then echo "That doesn't look like a GitHub token. Nothing saved."; exit 1; fi

# check it (the token goes to curl on its input, so it never appears in the list of running programs)
OUT="$(printf 'Authorization: Bearer %s\n' "$T" | curl -s -m 20 -H @- -H 'Accept: application/vnd.github+json' https://api.github.com/rate_limit || true)"
LIMIT="$(printf '%s' "$OUT" | python3 -c 'import json,sys
try: print(json.load(sys.stdin)["resources"]["core"]["limit"])
except Exception: print(0)')"
if [ "${LIMIT:-0}" -lt 1000 ]; then
  T=""; echo "GitHub didn't accept that token (or couldn't be reached). Nothing saved."; exit 1
fi
umask 077
printf '%s\n' "$T" > "$F.new" && chmod 600 "$F.new" && mv "$F.new" "$F"
T=""
echo "Signed in: update checks can now use $LIMIT an hour."
