#!/usr/bin/env bash
# The weekly leaderboards (board.civilinitiatives.org): adds the board_get() database function.
# Read-only: it only reads Pounds, right answers and game scores. Safe to re-run.   sudo bash install.sh
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
docker exec -i supabase-db psql -U postgres -d postgres -v ON_ERROR_STOP=1 -q < "$HERE/board_get.sql" && echo "board_get: added"
docker exec -i supabase-db psql -U postgres -d postgres -tA -c "select 'week started ' || public.board_week_start()"
docker exec -i supabase-db psql -U postgres -d postgres -tA -c "select 'this week so far: ' || (select count(distinct user_id) from pounds_ledger where at >= public.board_week_start() and amount > 0) || ' earning Pounds, ' || (select count(distinct user_id) from pence_log where at >= public.board_week_start() and key like 'learn:%') || ' answering, ' || (select count(distinct user_id) from game_scores where made_at >= public.board_week_start()) || ' playing'"
