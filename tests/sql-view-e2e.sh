#!/usr/bin/env bash
# FR-11/13: read-only SQL over the published view with statement restrictions.
set -euo pipefail
PROVIDER=${1:-sqlite}
SEEDC=${2:-/root/seedlang/.build/seedc}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
CONF="$T/provider.conf"
OUT="$T/provider.out"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
PID=""
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  [ -n "$PID" ] && wait "$PID" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"

case "$PROVIDER" in
  sqlite)
    "$EXE" seed "$SRC"
    SOURCE_KEYS="kind=sqlite
sqlite=$SRC"
    ;;
  postgres)
    export PGPASSWORD=seed
    psql -h 127.0.0.1 -U seed -d seed -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
DROP TABLE IF EXISTS items CASCADE;
DROP TABLE IF EXISTS items_change_log CASCADE;
DROP FUNCTION IF EXISTS dbmesh_items_cdc() CASCADE;
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT, price TEXT, version BIGINT, deleted INTEGER);
INSERT INTO items VALUES (1, 'alpha', '10.00', 1, 0), (2, 'beta', '20.00', 2, 0);
SQL
    SOURCE_KEYS="kind=postgres
host=127.0.0.1
dbport=5432
user=seed
password=seed
database=seed"
    ;;
  mysql)
    podman start seed-mysql >/dev/null 2>&1 || true
    podman exec -i seed-mysql mysql -uroot -proot seed >/dev/null <<'SQL'
DROP TRIGGER IF EXISTS items_cdc_insert;
DROP TRIGGER IF EXISTS items_cdc_update;
DROP TRIGGER IF EXISTS items_cdc_delete;
DROP TABLE IF EXISTS items_change_log;
DROP TABLE IF EXISTS items;
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT, price TEXT, version BIGINT, deleted INT);
INSERT INTO items VALUES (1, 'alpha', '10.00', 1, 0), (2, 'beta', '20.00', 2, 0);
SQL
    SOURCE_KEYS="kind=mysql
host=127.0.0.1
dbport=3307
user=seed
password=seed
database=seed"
    ;;
  *)
    echo "usage: sql-view-e2e.sh sqlite|postgres|mysql [/path/to/seedc]" >&2
    exit 2
    ;;
esac

printf '%s\nport=%s\ntoken=secret\nsql_max_rows=5\n' "$SOURCE_KEYS" "$PORT" >"$CONF"
"$EXE" serve "$CONF" >"$OUT" 2>&1 &
PID=$!
for i in $(seq 1 50); do grep -q listening "$OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$OUT" || { cat "$OUT"; exit 1; }

post_sql() {
  local body="$1"
  curl -sS -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
    --data-binary "$body" "http://127.0.0.1:$PORT/v1/sql"
}

STATUS=$(curl -sS -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' \
  --data-binary '{"sql":"select id from items"}' "http://127.0.0.1:$PORT/v1/sql")
[ "$STATUS" = "401" ]

R=$(post_sql '{"sql":"select id, name from items where id >= 1 order by id"}')
printf '%s\n' "$R" | grep -q '"columns":\["id","name"\]'
printf '%s\n' "$R" | grep -q '"row_count":2'
printf '%s\n' "$R" | grep -q '\[1,"alpha"\]'
printf '%s\n' "$R" | grep -q '\[2,"beta"\]'

R=$(post_sql '{"sql":"select name from items where name = '\''alpha'\''","limit":1}')
printf '%s\n' "$R" | grep -q '"row_count":1'
printf '%s\n' "$R" | grep -q '"alpha"'

R=$(post_sql '{"sql":"select * from items","limit":100}')
printf '%s\n' "$R" | grep -q '"limit":5'
printf '%s\n' "$R" | grep -q '"row_count":2'

R=$(post_sql '{"sql":"delete from items"}')
printf '%s\n' "$R" | grep -q 'SQL_ONLY_SELECT'

R=$(post_sql '{"sql":"select * from dbmesh_grants"}')
printf '%s\n' "$R" | grep -q 'SQL_TABLE_NOT_ALLOWED'

R=$(post_sql '{"sql":"select * from items; drop table items"}')
printf '%s\n' "$R" | grep -q 'SQL_MULTIPLE_STATEMENTS'

R=$(post_sql '{"sql":"select count(*) from items"}')
printf '%s\n' "$R" | grep -q 'SQL_FUNCTIONS_NOT_ALLOWED'

R=$(post_sql '{"sql":"select * from items join items"}')
printf '%s\n' "$R" | grep -q 'SQL_STATEMENT_NOT_ALLOWED'

# the dataset is unchanged
SNAP=$(curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$PORT/v1/datasets/items/snapshot?page=1&limit=10")
printf '%s\n' "$SNAP" | grep -q '"row_count":2'

echo "ok ($PROVIDER sql-view)"
