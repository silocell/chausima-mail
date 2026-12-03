#!/usr/bin/env bash
# Runs the Absorb tests on a throwaway Postgres (deleted afterwards).
# Needs Postgres 14+ binaries (pg_ctl/initdb) or Docker.   Usage: tests/run.sh
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(dirname "$HERE")
T=$(mktemp -d); PORT=${PORT:-55432}
cleanup() { [ -n "${CID:-}" ] && docker rm -f "$CID" >/dev/null 2>&1; [ -n "${PGBIN:-}" ] && $RUNAS "$PGBIN/pg_ctl -D $T/data -m immediate stop" >/dev/null 2>&1; rm -rf "$T"; }
trap cleanup EXIT

PGBIN=$(dirname "$(command -v pg_ctl 2>/dev/null || ls /usr/lib/postgresql/*/bin/pg_ctl 2>/dev/null | sort -V | tail -1 || true)")
if [ -x "$PGBIN/pg_ctl" ]; then
  RUNAS="bash -c"; [ "$(id -u)" = 0 ] && { chown -R postgres "$T"; RUNAS="su postgres -c"; }
  $RUNAS "$PGBIN/initdb -D $T/data -A trust -U postgres" >/dev/null
  $RUNAS "$PGBIN/pg_ctl -D $T/data -o '-p $PORT -k $T -c listen_addresses=' -l $T/log -w start" >/dev/null
  PSQL="psql -h $T -p $PORT -U postgres -d postgres -X -q"
elif command -v docker >/dev/null; then
  PGBIN=""; CID=$(docker run -d -e POSTGRES_HOST_AUTH_METHOD=trust postgres:16-alpine)
  until docker exec "$CID" pg_isready -U postgres >/dev/null 2>&1; do sleep 1; done; sleep 1
  PSQL="docker exec -i $CID psql -U postgres -d postgres -X -q"
else echo "Needs Postgres (pg_ctl) or Docker"; exit 2; fi

$PSQL -v ON_ERROR_STOP=1 < "$HERE/setup.sql" >/dev/null
$PSQL -v ON_ERROR_STOP=1 < "$ROOT/sql/absorb.sql" >/dev/null
$PSQL -v ON_ERROR_STOP=1 < "$ROOT/sql/absorb.sql" >/dev/null   # installing twice must be fine
$PSQL -v ON_ERROR_STOP=1 < "$HERE/app.sql" >/dev/null
OUT=$($PSQL < "$HERE/test.sql" 2>&1 | grep -vE '^(SET|RESET|DO|UPDATE|INSERT|DELETE|SELECT|CREATE|GRANT)( [0-9]+)*$|^$' || true)
echo "$OUT"
echo "$OUT" | grep -qE '^[0-9]+ passed, 0 failed$'
