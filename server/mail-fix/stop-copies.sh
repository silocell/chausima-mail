#!/usr/bin/env bash
# Stop the info@ logger emailing a copy of every email to the outside log inbox. Those copies were using up
# Oracle Email Delivery's 100-a-day allowance, and each failed copy made a "Delay in message delivery"
# warning that became a help desk ticket. Everything is still kept: Maintenance > Mail log and the help desk.
#   Run:  sudo bash stop-copies.sh            Undo:  sudo bash stop-copies.sh --undo  (asks for the log address)
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
E=/etc/chausima-logger.env; HERE=$(cd "$(dirname "$0")/../logger" && pwd)
[ -f $E ] || { echo "The info@ logger isn't installed - nothing to do."; exit 0; }
if [ "${1:-}" = --undo ]; then
  read -r -p "Log address to send copies to again: " to; [ -n "$to" ] || exit 1
  sed -i "s|^LOG_TO=.*|LOG_TO=$to|" $E
else
  grep -q '^LOG_TO=' $E && sed -n 's/^LOG_TO=/was: /p' $E | sed -E 's/[^@ ]+@/•••@/'
  sed -i 's|^LOG_TO=.*|LOG_TO=off|' $E
fi
install -m 755 "$HERE/info-logger.py" /usr/local/sbin/chausima-info-logger
systemctl restart chausima-info-logger; sleep 3
systemctl is-active --quiet chausima-info-logger && echo "info@ logger: running, copies $( [ "${1:-}" = --undo ] && echo ON || echo OFF )" || journalctl -u chausima-info-logger -n 10 --no-pager -o cat
