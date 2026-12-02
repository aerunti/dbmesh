#!/usr/bin/env bash
# PostgreSQL source -> SQLite sink. Requires psql plus the dev database used by
# the seed-libs PostgreSQL tests (seed/seed/seed on 127.0.0.1:5432).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
SINK="$T/sink.db"
CONF="$T/provider.conf"
OUT="$T/provider.out"
ERR="$T/provider.err"
PORT=18596
PID=""
cleanup() { if [ -n "$PID" ]; then kill "$PID" 2>/dev/null || true; wait "$PID" 2>/dev/null || true; fi; rm -rf "$T"; }
trap cleanup EXIT

export PGPASSWORD=seed
psql -h 127.0.0.1 -U seed -d seed -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
DROP TABLE IF EXISTS items;
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT, price TEXT, version BIGINT, deleted INTEGER);
INSERT INTO items VALUES (1, 'alpha', '10.00', 1, 0), (2, 'beta', '20.00', 2, 0);
SQL

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"
printf 'kind=postgres\nhost=127.0.0.1\ndbport=5432\nuser=seed\npassword=seed\ndatabase=seed\nport=%s\ntoken=secret\n' "$PORT" > "$CONF"
"$EXE" serve "$CONF" >"$OUT" 2>"$ERR" &
PID=$!
for i in $(seq 1 50); do grep -q listening "$OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$OUT" || { cat "$OUT" "$ERR"; exit 1; }

"$EXE" sync "$PORT" "$SINK" secret
DUMP=$("$EXE" dump "$SINK")
printf '%s\n' "$DUMP" | grep -q '^1|alpha|10.00|1$'
printf '%s\n' "$DUMP" | grep -q '^2|beta|20.00|2$'

psql -h 127.0.0.1 -U seed -d seed -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
UPDATE items SET name='beta-v2', price='22.00', version=3 WHERE id=2;
INSERT INTO items VALUES (4, 'delta', '40.00', 4, 0);
UPDATE items SET deleted=1, version=5 WHERE id=1;
SQL

"$EXE" sync "$PORT" "$SINK" secret
DUMP=$("$EXE" dump "$SINK")
printf '%s\n' "$DUMP" | grep -q '^2|beta-v2|22.00|3$'
printf '%s\n' "$DUMP" | grep -q '^4|delta|40.00|4$'
if printf '%s\n' "$DUMP" | grep -q '^1|'; then echo deleted-row-remained; exit 1; fi
echo ok
